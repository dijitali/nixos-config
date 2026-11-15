# Logs: Alloy tails Caddy's access log (every request to every site, see
# modules/web/sites.nix) and Caddy's own journal, and ships both to a
# single-binary Loki on this host; Grafana queries Loki.
#
# Exposure: Loki, Alloy and Grafana all listen on localhost only. Grafana is
# reached at https://<grafana.name>.<web.tailnet.zone>/ (o11y.int.ieuan.net),
# a tailnet-only site: private DNS name, certificate from the family CA, and
# Caddy refuses anything not from a tailnet address (modules/web/tailnet.nix).
#
# State (Loki chunks/index, Alloy positions, Grafana's database) lives under
# /var/lib/{loki,alloy,grafana}; the host persists them.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.observability;
  lokiPort = 3100;
  grafanaPort = 3000;

  alloyConfig = pkgs.replaceVars ./config.alloy {
    accessLog = config.web.accessLog;
    lokiPush = "http://127.0.0.1:${toString lokiPort}/loki/api/v1/push";
  };

  # Fails the build on a config error rather than leaving Alloy unhealthy.
  alloyValidated = pkgs.runCommand "config.alloy" { } ''
    ${lib.getExe config.services.alloy.package} validate ${alloyConfig}
    cp ${alloyConfig} $out
  '';
in
{
  options.observability = {
    enable = lib.mkEnableOption "Loki, Alloy and Grafana for Caddy's logs";

    retention = lib.mkOption {
      type = lib.types.str;
      default = "90d";
      description = "How long Loki keeps logs.";
    };

    grafana.name = lib.mkOption {
      type = lib.types.str;
      default = "o11y";
      description = "Name of Grafana's tailnet-only site, under `web.tailnet.zone`.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.loki = {
      enable = true;
      configuration = {
        auth_enabled = false;
        server = {
          http_listen_address = "127.0.0.1";
          http_listen_port = lokiPort;
          grpc_listen_address = "127.0.0.1";
          grpc_listen_port = 9096;
          log_level = "warn";
        };
        # Its components find each other at these advertised addresses, which
        # otherwise default to the first public interface's, where nothing
        # listens.
        frontend.address = "127.0.0.1";
        common = {
          instance_addr = "127.0.0.1";
          path_prefix = config.services.loki.dataDir;
          replication_factor = 1;
          ring = {
            instance_addr = "127.0.0.1";
            kvstore.store = "inmemory";
          };
          storage.filesystem = {
            chunks_directory = "${config.services.loki.dataDir}/chunks";
            rules_directory = "${config.services.loki.dataDir}/rules";
          };
        };
        schema_config.configs = [
          {
            from = "2026-11-01";
            store = "tsdb";
            object_store = "filesystem";
            schema = "v13";
            index = {
              prefix = "index_";
              period = "24h";
            };
          }
        ];
        limits_config.retention_period = cfg.retention;
        compactor = {
          working_directory = "${config.services.loki.dataDir}/compactor";
          retention_enabled = true;
          delete_request_store = "filesystem";
        };
        analytics.reporting_enabled = false;
      };
    };

    services.alloy = {
      enable = true;
      # UI/API on localhost only (its default), no usage reporting.
      extraFlags = [
        "--server.http.listen-addr=127.0.0.1:12345"
        "--disable-reporting"
      ];
    };
    environment.etc."alloy/config.alloy".source = alloyValidated;

    # A static user rather than the module's DynamicUser, so its state
    # (file positions; losing them re-ships the log) sits at /var/lib/alloy,
    # which persists cleanly, instead of under /var/lib/private.
    users.users.alloy = {
      isSystemUser = true;
      group = "alloy";
    };
    users.groups.alloy = { };
    systemd.services.alloy = {
      after = [ "loki.service" ];
      serviceConfig = {
        DynamicUser = lib.mkForce false;
        User = "alloy";
        Group = "alloy";
        # Read the access log (caddy:caddy 0640); systemd-journal comes from
        # the module.
        SupplementaryGroups = [ "caddy" ];
      };
    };

    services.grafana = {
      enable = true;
      settings = {
        server = {
          # Reached through Caddy only.
          http_addr = "127.0.0.1";
          http_port = grafanaPort;
          root_url = "https://${cfg.grafana.name}.${config.web.tailnet.zone}/";
        };
        # Generated on first start (below) and persisted with the database.
        security.secret_key = "$__file{${config.services.grafana.dataDir}/secret_key}";
        users.allow_sign_up = false;
        analytics = {
          reporting_enabled = false;
          check_for_updates = false;
          check_for_plugin_updates = false;
          feedback_links_enabled = false;
        };
      };
      provision = {
        enable = true;
        datasources.settings.datasources = [
          {
            name = "Loki";
            uid = "loki";
            type = "loki";
            url = "http://127.0.0.1:${toString lokiPort}";
            isDefault = true;
          }
        ];
      };
    };
    systemd.services.grafana.preStart = lib.mkBefore ''
      if [ ! -s ${config.services.grafana.dataDir}/secret_key ]; then
        (umask 077; head -c 32 /dev/urandom | base64 > ${config.services.grafana.dataDir}/secret_key)
      fi
    '';

    web.tailnet.sites.${cfg.grafana.name} = "127.0.0.1:${toString grafanaPort}";
  };
}
