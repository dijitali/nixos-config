# Services reachable only over the tailnet, at <name>.<zone> (int.jnkns.uk):
# private names, private certificates, nothing public.
#
#   DNS   CoreDNS answers for the zone on tailscale0 only, with this server's
#         tailnet addresses. vps-config's Tailscale config routes the zone to
#         it (split DNS), so only tailnet devices resolve these names; the
#         public jnkns.uk zone has no int.jnkns.uk at all.
#   TLS   Caddy issues each site's certificate from an intermediate of the
#         family root CA (already trusted on our devices), so no name ever
#         reaches a Certificate Transparency log. The root's key never leaves
#         wherever it lives: scripts/sign-tailnet-intermediate.sh issues a
#         name-constrained intermediate, installed in `caDir`.
#   Access  Caddy listens on every interface, so each site aborts any request
#         not from a tailnet address (and Tailscale's ACL decides which of
#         those get here at all).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.web.tailnet;
  enabled = cfg.sites != { };

  # systemd copies these out of the root-only secrets dir for Caddy.
  credentials = [
    "root.crt"
    "intermediate.crt"
    "intermediate.key"
  ];
  credPath = name: "/run/credentials/caddy.service/tailnet-ca-${name}";

  # Tailscale's address ranges (CGNAT IPv4, ULA IPv6).
  tailnetRanges = "100.64.0.0/10 fd7a:115c:a1e0::/48";

  iface = config.services.tailscale.interfaceName;

  # The zone, built at start from tailscale0's addresses, so they are never
  # pinned in this repo.
  zoneFile = "/run/coredns/${cfg.zone}.zone";
  names = [ "ns" ] ++ lib.attrNames cfg.sites;
  writeZone = pkgs.writeShellScript "tailnet-dns-zone" ''
    set -euo pipefail
    export PATH=${
      lib.makeBinPath [
        pkgs.iproute2
        pkgs.jq
        pkgs.coreutils
      ]
    }
    addrs() { ip -j addr show dev ${iface} | jq -r --arg f "$1" '.[].addr_info[] | select(.family == $f and .scope == "global") | .local'; }
    # tailscaled brings the interface up after boot; wait for its addresses.
    for _ in $(seq 60); do
      v4=$(addrs inet) && [ -n "$v4" ] && break
      sleep 2
    done
    [ -n "''${v4:-}" ] || { echo "no IPv4 address on ${iface}" >&2; exit 1; }
    v6=$(addrs inet6)
    {
      echo '$ORIGIN ${cfg.zone}.'
      echo '$TTL 300'
      echo "@ IN SOA ns.${cfg.zone}. hostmaster.${cfg.zone}. $(date +%s) 3600 600 86400 300"
      echo '@ IN NS ns'
      for name in ${lib.escapeShellArgs names}; do
        for a in $v4; do echo "$name IN A $a"; done
        for a in $v6; do echo "$name IN AAAA $a"; done
      done
    } > ${zoneFile}
  '';
in
{
  options.web.tailnet = {
    zone = lib.mkOption {
      type = lib.types.str;
      default = "int.jnkns.uk";
      description = "Private zone the sites are named in (must match the intermediate's name constraint).";
    };

    sites = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        o11y = "127.0.0.1:3000";
      };
      description = ''
        Tailnet-only sites, as name (under `zone`) to the local upstream Caddy
        reverse-proxies to.
      '';
    };

    caDir = lib.mkOption {
      type = lib.types.str;
      default = "/nix/persist/secrets/tailnet-ca";
      description = ''
        Directory holding root.crt, intermediate.crt and intermediate.key, as
        written by scripts/sign-tailnet-intermediate.sh.
      '';
    };
  };

  config = lib.mkIf enabled {
    web.globalConfig = ''
      # Nothing here should touch the server's own trust store.
      skip_install_trust
      pki {
        ca tailnet {
          name "Tailnet (${cfg.zone})"
          root {
            cert ${credPath "root.crt"}
          }
          intermediate {
            cert ${credPath "intermediate.crt"}
            key ${credPath "intermediate.key"}
          }
        }
      }
    '';

    web.extraConfig = lib.concatStrings (
      lib.mapAttrsToList (name: upstream: ''
        ${name}.${cfg.zone} {
          tls {
            issuer internal {
              ca tailnet
            }
          }
          @outside not remote_ip ${tailnetRanges}
          abort @outside
          reverse_proxy ${upstream}
        }
      '') cfg.sites
    );

    systemd.services.caddy.serviceConfig.LoadCredential = map (
      name: "tailnet-ca-${name}:${cfg.caDir}/${name}"
    ) credentials;

    # Without the CA files Caddy can't load its config, which would take
    # every public site down with it. Refuse the switch (deploy or
    # auto-upgrade) instead, leaving the running generation in place.
    # Likewise refuse an intermediate whose name constraint doesn't cover the
    # zone (e.g. after changing `zone`): Caddy would issue certificates that
    # every client rejects.
    system.preSwitchChecks.tailnetCa = ''
      for f in ${lib.escapeShellArgs credentials}; do
        if [ ! -s ${lib.escapeShellArg cfg.caDir}/"$f" ]; then
          echo "web.tailnet: ${cfg.caDir}/$f is missing; install the tailnet CA first (README: Tailnet services)" >&2
          exit 1
        fi
      done
      if ! ${lib.getExe pkgs.openssl} x509 -in ${lib.escapeShellArg cfg.caDir}/intermediate.crt -noout -ext nameConstraints \
          | grep -qxF ${lib.escapeShellArg "      DNS:${cfg.zone}"}; then
        echo "web.tailnet: ${cfg.caDir}/intermediate.crt isn't constrained to ${cfg.zone}; re-issue it with scripts/sign-tailnet-intermediate.sh" >&2
        exit 1
      fi
    '';

    services.coredns = {
      enable = true;
      config = ''
        ${cfg.zone} {
          bind ${iface}
          file ${zoneFile}
          errors
        }
      '';
    };
    systemd.services.coredns = {
      after = [ "tailscaled.service" ];
      wants = [ "tailscaled.service" ];
      serviceConfig = {
        RuntimeDirectory = "coredns";
        ExecStartPre = [ writeZone ];
      };
    };

    # DNS on the tailnet only; 443 is already open everywhere.
    networking.firewall.interfaces.${iface} = {
      allowedTCPPorts = [ 53 ];
      allowedUDPPorts = [ 53 ];
    };
  };
}
