# Caddy serving a set of sites, each defined by its own repo.
#
# Contract: a site is a flake input whose outputs include `caddyConfig`, a
# self-contained Caddyfile fragment (no relative imports) that refers to any
# files of its own by store path. This module knows nothing about individual
# sites: the host lists them in `web.sites`, and each repo's flake owns how its
# config and files fit together.
#
# The sites are written to the store as <name>.Caddyfile, imported by a small
# top-level Caddyfile, and the whole thing is adapted to JSON with `caddy adapt`
# at build time, so a broken site fails the build rather than the deploy. To
# roll out a site change: commit to the site repo, `nix flake update <input>`
# here, and deploy.
#
# Access logging is owned here, not by the sites: the Caddyfile can only turn
# it on per site block, so the adapted JSON is patched to log every request on
# every server to one JSON file (`web.accessLog`), which Alloy ships to Loki
# (modules/observability). Any `log` block in a site's config is overridden.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.web;
  caddy = config.services.caddy.package;

  sites = pkgs.linkFarm "caddy-sites" (
    lib.mapAttrsToList (name: site: {
      name = "${name}.Caddyfile";
      path = pkgs.writeText "${name}.Caddyfile" site.caddyConfig;
    }) cfg.sites
  );

  # The admin endpoint stays at its localhost-only default: the unit's reload
  # (on config change, and any `systemctl reload caddy` after pushing content)
  # goes through it.
  caddyfile = pkgs.writeText "Caddyfile" ''
    {
      # ACME account email, for certificate expiry/problem notices.
      email ${cfg.acmeEmail}${lib.optionalString cfg.localCerts "\n  local_certs"}
    ${cfg.globalConfig}
    }
    import ${sites}/*.Caddyfile
    ${cfg.extraConfig}
  '';

  # Every server logs every host (an empty `logs` drops the per-host
  # logger_names/skip_hosts the Caddyfile adapter derives from `log` blocks),
  # to one `access` logger; the default logger (stderr, so the journal) keeps
  # everything else. Sites' own named loggers are dropped with the rest of
  # `logging.logs`. Credentials (Authorization, Cookie) stay redacted.
  accessLogFilter = pkgs.writeText "caddy-access-log.jq" ''
    .apps.http.servers |= map_values(.logs = {})
    | .logging.logs = {
        default: { exclude: ["http.log.access"] },
        access: {
          include: ["http.log.access"],
          encoder: { format: "json" },
          writer: {
            output: "file",
            filename: $path,
            # Group-readable, for Alloy (in the caddy group).
            mode: "0640",
            # Loki holds the history; this is only a buffer.
            roll_size_mb: 50,
            roll_keep: 3,
            roll_keep_days: 7
          }
        }
      }
  '';

  # Fails the build on any config error. `adapt` parses and converts without
  # provisioning, so missing runtime paths (pushed content, log dirs) are fine.
  validated = pkgs.runCommand "caddy.json" { nativeBuildInputs = [ pkgs.jq ]; } ''
    export HOME=$TMPDIR
    ${caddy}/bin/caddy adapt --adapter caddyfile --config ${caddyfile} \
      | jq --arg path ${lib.escapeShellArg cfg.accessLog} -f ${accessLogFilter} > $out
  '';
in
{
  imports = [ ./tailnet.nix ];

  options.web = {
    sites = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.addCheck lib.types.attrs (site: site ? caddyConfig && builtins.isString site.caddyConfig)
      );
      default = { };
      example = lib.literalExpression "{ my-site = inputs.my-site; }";
      description = ''
        Sites to serve, keyed by name. Each value is a flake (input) whose
        outputs include `caddyConfig`, a self-contained Caddyfile fragment.
      '';
    };

    acmeEmail = lib.mkOption {
      type = lib.types.str;
      description = "Email for the ACME account (certificate expiry/problem notices).";
    };

    globalConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Lines for the top-level Caddyfile's global options block.";
    };

    extraConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = ''
        Caddyfile site blocks for services on this host itself (not a site
        repo), appended after the sites.
      '';
    };

    accessLog = lib.mkOption {
      type = lib.types.str;
      default = "/var/log/caddy/access.log";
      readOnly = true;
      description = "JSON access log of every request to every site (rolled by Caddy).";
    };

    localCerts = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Issue every certificate from Caddy's internal CA instead of ACME, for
        test VMs that are not reachable at the sites' public names.
      '';
    };
  };

  config = lib.mkIf (cfg.sites != { }) {
    services.caddy = {
      enable = true;
      # Native JSON, already adapted (and patched) at build time above.
      adapter = null;
      configFile = validated;
      # Plugins the site configs rely on: caddy-ratelimit for `rate_limit`
      # (tone-ieuan-net). Not in the binary cache, so whichever machine builds
      # the system compiles it, once per Caddy or plugin version. `hash`
      # changes whenever nixpkgs moves Caddy: Renovate's lock updates refresh
      # it with scripts/update-caddy-hash.sh (run that by hand after a manual
      # `nix flake update`).
      package = pkgs.caddy.withPlugins {
        plugins = [ "github.com/mholt/caddy-ratelimit@v0.1.1-0.20260612195517-5625512f24f6" ];
        hash = "sha256-4RCeAQa+1WsUpCn+q78XRq280yNMRAQzpPxvLZmUiSs=";
      };
    };

    # Caddy's data dir holds ACME account and certificate keys. systemd
    # re-applies StateDirectoryMode on every start (default 0755), which would
    # override a stricter mode on a persisted directory, so set it here.
    systemd.services.caddy.serviceConfig.StateDirectoryMode = "0700";

    # On PATH for debugging (`caddy validate`, `caddy adapt`) with the same
    # plugins as the service.
    environment.systemPackages = [ caddy ];

    networking.firewall.allowedTCPPorts = [
      80
      443
    ];
  };
}
