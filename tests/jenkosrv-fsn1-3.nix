# NixOS VM test of jenkosrv-fsn1-3: boots the real host config (with the
# Hetzner-, tailnet- and ACME-specific parts swapped out below) next to a
# client machine. This file only checks the server itself: a clean boot, the
# firewall, that Caddy serves every site host with a certificate, the
# memory-pressure and auto-upgrade settings, and that state on /persist
# survives a reboot of the tmpfs root. How each site behaves
# is tested in that site's own repo.
#
#   nix build .#checks.x86_64-linux.jenkosrv-fsn1-3 -L   # or `make test-server`
{ inputs, pkgs }:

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
        memorySize = 2048;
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
      # Keep the auto-upgrade unit so its script and hooks can be checked, but
      # never let it run: it fetches from GitHub.
      systemd.timers.nixos-upgrade.enable = lib.mkForce false;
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
      # Fails unless setting TCP_ULP "tls" on a connected socket is refused
      # with ENOENT (no such ULP, as the module couldn't load).
      tcpUlpTls = pkgs.writeText "tcp-ulp-tls.py" ''
        import errno, socket
        s = socket.create_connection(("127.0.0.1", 22))
        try:
            s.setsockopt(socket.IPPROTO_TCP, 31, b"tls")  # TCP_ULP
        except OSError as e:
            assert e.errno == errno.ENOENT, e
        else:
            raise SystemExit("TCP_ULP tls was accepted")
      '';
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
          client.fail(f"nc -z -w 5 {server_ip} 2019")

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

      with subtest("memory pressure: zram swap, protected services, bounded scan"):
          server.wait_until_succeeds("swapon --show=NAME --noheadings | grep -q zram")
          for unit in ("caddy", "sshd"):
              score = server.succeed(f"systemctl show -P OOMScoreAdjust {unit}.service").strip()
              assert score == "-500", f"{unit}: OOMScoreAdjust={score}"
          def prop(name):
              return server.succeed(f"systemctl show -P {name} vuln-scan.service").strip()
          assert prop("MemoryHigh") == str(1536 * 2**20), prop("MemoryHigh")
          assert prop("MemoryMax") == str(2560 * 2**20), prop("MemoryMax")
          assert prop("MemorySwapMax") == str(512 * 2**20), prop("MemorySwapMax")
          for key, val in (("vm.swappiness", "180"), ("vm.page-cluster", "0")):
              got = server.succeed(f"sysctl -n {key}").strip()
              assert got == val, f"{key}={got}"
          assert prop("OOMScoreAdjust") == "500", prop("OOMScoreAdjust")
          # systemd reports the policy as its number: 5 is SCHED_IDLE.
          assert prop("CPUSchedulingPolicy") == "5", prop("CPUSchedulingPolicy")

      with subtest("kTLS module cannot be loaded (Dirty Wrap mitigation)"):
          # The module exists, so only the install rule can be what stops it,
          # for its name and for the alias the kernel asks for.
          server.succeed("modinfo -F filename tls")
          for name in ["tls", "tcp-ulp-tls"]:
              server.succeed(f"modprobe -n -v {name} | grep -q 'install .*/false'")
              server.fail(f"modprobe {name}")
          # The exploit's route: TCP_ULP "tls" makes the kernel autoload
          # tcp-ulp-tls. Run as root, as unprivileged callers can't autoload.
          server.succeed("${pkgs.python3.interpreter} ${tcpUlpTls}")
          server.fail("grep -qw '^tls' /proc/modules")

      with subtest("auto-upgrade may reboot inside its window, without --upgrade"):
          script = server.succeed(
              "cat $(systemctl show -P ExecStart nixos-upgrade.service"
              " | grep -o '/nix/store/[^ ;]*nixos-upgrade-start' | head -1)"
          )
          assert "nixos-rebuild boot" in script, script
          assert "shutdown -r +1" in script, script
          assert 'lower="04:00"' in script and 'upper="06:00"' in script, script
          assert "--upgrade" not in script, script

      with subtest("auto-upgrade clears an oversized nix cache first"):
          pre = server.succeed(
              "systemctl show -P ExecStartPre nixos-upgrade.service"
              " | grep -o 'path=[^ ;]*' | head -1 | cut -d= -f2"
          ).strip()
          assert pre, "nixos-upgrade has no ExecStartPre"
          # Under the 200 MiB cap: left alone.
          server.succeed("mkdir -p /root/.cache/nix/gitv3/repo && head -c 10M /dev/zero > /root/.cache/nix/gitv3/repo/pack")
          server.succeed(pre)
          server.succeed("test -f /root/.cache/nix/gitv3/repo/pack")
          # Over it: cleared whole.
          server.succeed("head -c 210M /dev/zero > /root/.cache/nix/gitv3/repo/big")
          server.succeed(pre)
          server.fail("test -e /root/.cache/nix")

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
