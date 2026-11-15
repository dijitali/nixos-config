# NixOS VM test of jenkosrv-fsn1-3: boots the real host config (with the
# Hetzner-, tailnet- and ACME-specific parts swapped out below) next to a
# client machine. This file only checks the server itself: a clean boot, the
# firewall, that Caddy serves every site host with a certificate, that its
# access log reaches Loki and Grafana, and that state on /persist survives a
# reboot of the tmpfs root. How each site behaves
# is tested in that site's own repo.
#
#   nix build .#checks.x86_64-linux.jenkosrv-fsn1-3 -L   # or `make test-server`
{ inputs, pkgs }:

let
  # A throwaway root and its intermediate, issued by the same script as the
  # real one, standing in for the family CA in /nix/persist/secrets.
  tailnetCa = pkgs.runCommand "test-tailnet-ca" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
      -keyout root.key -out root.crt -days 30 -subj "/CN=Test Root" \
      -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign
    ROOT_KEY_FILE=root.key bash ${../scripts/sign-tailnet-intermediate.sh} root.crt $out
  '';

  # Stands in for tailscale0's address (Tailscale itself is off in the test).
  tailnetIp = "100.100.10.1";
in
pkgs.testers.runNixOSTest {
  name = "jenkosrv-fsn1-3";

  node.specialArgs = {
    inherit inputs;
    hostname = "jenkosrv-fsn1-3";
    user = "ieuan";
    headless = true;
  };

  nodes.server =
    { lib, ... }:
    {
      imports = [
        ../hosts/jenkosrv-fsn1-3
        ../users/ieuan/server.nix
      ];

      # Like production, / is a tmpfs and runtime state lives on a separate
      # disk at /persist (the Hetzner volume; matched there by vendor/model,
      # here by serial).
      virtualisation = {
        diskImage = null;
        # Loki, Alloy and Grafana on top of Caddy.
        memorySize = 3072;
        emptyDiskImages = [
          {
            size = 512;
            driveConfig.deviceExtraOpts.serial = "persist";
          }
        ];
        fileSystems."/persist" = {
          device = "/dev/disk/by-id/virtio-persist";
          fsType = "ext4";
          autoFormat = true;
          neededForBoot = true;
        };
      };

      # No Hetzner metadata service, tailnet key or public DNS for ACME here.
      server.hetznerMetadataIPv6 = lib.mkForce false;
      services.tailscale.enable = lib.mkForce false;
      web.localCerts = true;
      web.tailnet.caDir = "${tailnetCa}";
      # tailscale0, as a dummy interface with a tailnet address.
      systemd.network.netdevs."50-tailscale0".netdevConfig = {
        Name = "tailscale0";
        Kind = "dummy";
      };
      systemd.network.networks."50-tailscale0" = {
        matchConfig.Name = "tailscale0";
        address = [ "${tailnetIp}/32" ];
      };
      environment.systemPackages = [ pkgs.dig ];
      system.autoUpgrade.enable = lib.mkForce false;
      # The test framework configures the network on eth1; production's
      # catch-all DHCP network would claim it first.
      systemd.network.networks."10-wan".enable = false;
      # QEMU boots the kernel directly; GRUB would target the real disk.
      boot.loader.grub.enable = lib.mkForce false;
    };

  nodes.client =
    { pkgs, ... }:
    {
      environment.systemPackages = [ pkgs.netcat ];
    };

  testScript =
    { nodes, ... }:
    let
      sites = nodes.server.web.sites;
    in
    ''
      import json

      server_ip = "${nodes.server.networking.primaryIPAddress}"

      def walk(node):
          """Every dict anywhere inside a JSON value."""
          if isinstance(node, dict):
              yield node
              node = list(node.values())
          if isinstance(node, list):
              for item in node:
                  yield from walk(item)

      start_all()

      with subtest("server boots cleanly"):
          server.wait_for_unit("multi-user.target")
          server.succeed("findmnt -n /persist")
          server.succeed("findmnt -n /var/lib/caddy")
          failed = server.succeed("systemctl list-units --failed --plain --no-legend").strip()
          assert failed == "", f"failed units:\n{failed}"

      server.wait_for_unit("caddy.service")
      server.wait_for_open_port(443)
      client.wait_for_unit("multi-user.target")

      with subtest("firewall: only SSH, HTTP and HTTPS reachable"):
          for port in (22, 80, 443):
              client.succeed(f"nc -z -w 5 {server_ip} {port}")
          # DNS (tailnet only), Caddy admin, Grafana, Loki HTTP/gRPC, Alloy.
          for port in (53, 2019, 3000, 3100, 9096, 12345):
              client.fail(f"nc -z -w 5 {server_ip} {port}")

      # Site hosts, from the config Caddy is running (its admin API, localhost
      # only), so this file needs no list of them.
      config = json.loads(server.succeed("curl -sf localhost:2019/config/"))
      https_hosts = set()
      for srv in config["apps"]["http"]["servers"].values():
          if ":443" in srv.get("listen", []):
              https_hosts.update(h for d in walk(srv.get("routes", [])) for h in d.get("host", []))
      assert len(https_hosts) >= ${toString (builtins.length (builtins.attrNames sites))}, https_hosts

      with subtest("every site host has a certificate and answers over HTTP"):
          server.wait_until_succeeds(
              "for h in " + " ".join(sorted(https_hosts))
              + "; do test -n \"$(find /var/lib/caddy -name \"$h.crt\")\" || exit 1; done",
              timeout=60,
          )
          for host in sorted(https_hosts):
              code = client.succeed(
                  f"curl -s -o /dev/null -w '%{{http_code}}' --resolve {host}:80:{server_ip} http://{host}/"
              )
              assert int(code) < 500, f"http://{host}/: {code}"

      with subtest("access log reaches Loki, and Grafana can query it"):
          server.succeed("test \"$(stat -c %a:%G ${nodes.server.web.accessLog})\" = 640:caddy")
          server.wait_for_unit("loki.service")
          server.wait_for_unit("alloy.service")
          server.wait_until_succeeds(
              "curl -sfG localhost:3100/loki/api/v1/query_range"
              " --data-urlencode 'query={job=\"caddy-access\"}' --data-urlencode since=1h"
              " | grep -q 'handled request'",
              timeout=120,
          )
          server.wait_for_unit("grafana.service")
          server.wait_until_succeeds("curl -sf localhost:3000/api/health", timeout=60)
          # Same query through Grafana's provisioned datasource (admin/admin
          # until first login).
          server.succeed(
              "curl -sf -u admin:admin"
              " localhost:3000/api/datasources/proxy/uid/loki/loki/api/v1/label/job/values"
              " | grep -q caddy-access"
          )

      with subtest("tailnet-only site: private DNS, family-CA certificate, tailnet clients only"):
          server.wait_for_unit("coredns.service")
          assert server.succeed("dig +short @${tailnetIp} o11y.int.ieuan.net A").strip() == "${tailnetIp}"
          assert "NXDOMAIN" in server.succeed("dig @${tailnetIp} nope.int.ieuan.net A")
          # From a tailnet address, verified against the root alone.
          server.wait_until_succeeds(
              "curl -sf --cacert ${tailnetCa}/root.crt --resolve o11y.int.ieuan.net:443:${tailnetIp}"
              " https://o11y.int.ieuan.net/api/health",
              timeout=60,
          )
          # Anyone else reaching Caddy gets the connection dropped.
          client.fail(
              f"curl -sk --max-time 10 --resolve o11y.int.ieuan.net:443:{server_ip} https://o11y.int.ieuan.net/api/health"
          )

      with subtest("state on /persist survives a reboot"):
          machine_id = server.succeed("cat /etc/machine-id")
          certs = server.succeed("find /var/lib/caddy -name '*.crt' | sort")
          server.shutdown()
          server.start()
          server.wait_for_unit("caddy.service")
          assert server.succeed("cat /etc/machine-id") == machine_id
          assert server.succeed("find /var/lib/caddy -name '*.crt' | sort") == certs
    '';
}
