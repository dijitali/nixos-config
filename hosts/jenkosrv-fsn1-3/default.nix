# Host: jenkosrv-fsn1-3 (Hetzner Cloud cx23, Falkenstein)
#
# Headless web server, installed by nixos-anywhere from vps-config's OpenTofu
# (see vps-config/docs/nixos-migration.md). Everything reusable lives under
# ../../modules; only the disk layout and this machine's addresses belong here.
{
  inputs,
  modulesPath,
  ...
}:

{
  imports = [
    # Hetzner Cloud runs KVM/QEMU guests: virtio drivers in the initrd.
    (modulesPath + "/profiles/qemu-guest.nix")

    inputs.disko.nixosModules.disko
    ./disk-config.nix

    ../../modules/server.nix
    ../../modules/impermanence.nix
    ../../modules/web/sites.nix
    ../../modules/locale.nix
    ../../modules/nix.nix
    ../../modules/vuln-scan

    inputs.tone-ieuan-net.nixosModules.default
  ];

  networking.hostName = "jenkosrv-fsn1-3";

  # IPv4 from DHCP; IPv6 from the Hetzner metadata service at boot, so the
  # primary IPs created in vps-config are never pinned here.
  server.hetznerMetadataIPv6 = true;
  server.tailscaleTags = [ "tag:server" ];

  # Sites served by Caddy (modules/web/sites.nix): each is a flake input whose
  # `caddyConfig` output is its self-contained Caddy config.
  web.acmeEmail = "hi@ieuan.net";
  web.sites = {
    inherit (inputs)
      ieuan-net
      ieuan-co-uk
      jensys-uk
      net-diagnostics
      jnkns-uk
      tone-ieuan-net
      ;
  };

  # iptone's backend, on loopback where its Caddy config proxies to.
  services.iptone.enable = true;

  # Weekly vulnerability report by email (modules/vuln-scan). The Fastmail app
  # password is written by vps-config's install script.
  security.vulnScan = {
    enable = true;
    mailTo = "hi@ieuan.net";
    smtp.passwordFile = "/nix/persist/secrets/smtp-password";
    # vulnix runs in vps-config's weekly workflow (vuln-scan.yml): its NVD
    # cache rebuild doesn't fit in this server's memory.
    scanners = [ "govulncheck" ];
    goIgnore = {
      "GO-2026-5932" =
        "Deprecation notice for x/crypto/openpgp (linked by Caddy and Tailscale) with no fixed version; nothing to upgrade to.";
    };
  };

  # ieuan-net's built content is pushed, not built by Nix (it needs a GPG key
  # and Spotify credentials): `mise run deploy` rsyncs it into /var/www/public
  # as ieuan, keeping replaced files under /var/backups/ieuan-net.
  systemd.tmpfiles.rules = [
    "d /var/www/public 0755 ieuan users -"
    "d /var/backups/ieuan-net 0755 ieuan users -"
  ];

  # State that must survive the wipe-on-boot root, on the /persist volume (see
  # modules/impermanence.nix for the baseline list).
  environment.persistence."/persist".directories = [
    # ACME account and certificates; losing them each boot would hit Let's
    # Encrypt rate limits.
    {
      directory = "/var/lib/caddy";
      user = "caddy";
      group = "caddy";
      mode = "0700";
    }
    # What the last vulnerability report listed, so the next one can say
    # what's new and what's resolved; and vulnix's NVD cache (~200 MB, slow
    # to rebuild).
    "/var/lib/vuln-scan"
    "/var/cache/vuln-scan"
    # ieuan-net's pushed site content (site configs come from Nix).
    {
      directory = "/var/www";
      mode = "0755";
    }
    {
      directory = "/var/backups/ieuan-net";
      user = "ieuan";
      group = "users";
      mode = "0755";
    }
  ];

  # Shell history (histFile in users/ieuan/server.nix).
  environment.persistence."/persist".users.ieuan.directories = [
    {
      directory = ".local/state/zsh";
      mode = "0700";
    }
  ];

  # GRUB rather than systemd-boot: Hetzner Cloud boots x86 VMs via legacy BIOS
  # unless UEFI is requested, and this combination (plus the EF02 partition in
  # disk-config.nix) works in both modes. disko supplies `devices`.
  boot.loader.grub = {
    efiSupport = true;
    efiInstallAsRemovable = true;
  };
  # Headless: the menu is only reachable from Hetzner's web console, so keep a
  # short window for picking an older generation instead of the 5 s default.
  boot.loader.timeout = 1;

  # Let the daily auto-upgrade (modules/nix.nix, 04:40) reboot when it's
  # needed. nixpkgs' module builds the new generation with `nixos-rebuild boot`,
  # then compares the kernel, kernel modules and initrd to the booted system.
  # If they match it just switches, as before; if they differ it reboots
  # within a minute, so kernel fixes are applied instead of waiting for a
  # manual reboot. That is whenever the kernel or initrd changes, which on
  # the 6.18 LTS kernel is roughly weekly after a nixpkgs lock bump. The
  # window keeps a catch-up run (the timer is Persistent, so a run missed
  # while the server was down fires right after boot) from rebooting the
  # server mid-day. Outside the window a kernel change is left
  # staged for the next boot and nothing is switched until the next 04:40 run.
  # The window bounds are exclusive and must contain 04:40.
  system.autoUpgrade = {
    allowReboot = true;
    rebootWindow = {
      lower = "04:00";
      upper = "06:00";
    };
  };

  # This value determines the NixOS release from which the default settings
  # for stateful data were taken. Do not change without reading the docs.
  system.stateVersion = "26.05";
}
