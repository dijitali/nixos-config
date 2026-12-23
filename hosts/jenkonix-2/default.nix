# Host: jenkonix-2 (Dell XPS 13 9310)
#
# This file wires together the hardware profile, the shared modules and the
# host-specific bits (hostname, disk encryption, state version). Everything
# reusable lives under ../../modules; only things genuinely unique to this
# machine belong here.
{ inputs, pkgs, ... }:

{
  imports = [
    # Machine-generated hardware scan. Generate with `nixos-generate-config`
    # and copy the result here as ./hardware-configuration.nix, then `git add`
    # it so the flake can see it (untracked files are invisible to flakes).
    ./hardware-configuration.nix

    # Hardware quirks/optimisations for this exact laptop.
    inputs.nixos-hardware.nixosModules.dell-xps-13-9310

    # Shared system modules.
    ../../modules/boot.nix
    ../../modules/networking.nix
    ../../modules/desktop.nix
    ../../modules/hardware.nix
    ../../modules/power.nix
    ../../modules/security.nix
    ../../modules/secure-boot.nix
    ../../modules/locale.nix
    ../../modules/packages.nix
    ../../modules/nix.nix
  ];

  networking.hostName = "jenkonix-2";

  # The root LUKS device (luks-c54ac17e...) is declared in
  # ./hardware-configuration.nix. Encrypted swap lives on a second LUKS
  # partition: nixos-generate-config emits the swapDevices entry pointing at
  # /dev/mapper/luks-58f3676b... but NOT the unlock entry for it, so it must be
  # declared here or the swap mapper never opens and the swap unit fails at
  # boot. (If a future hardware-configuration.nix regeneration starts emitting
  # this same entry, remove it here to avoid a duplicate definition.)
  boot.initrd.luks.devices."luks-58f3676b-64b0-4165-88f1-366ef142fbcf".device =
    "/dev/disk/by-uuid/58f3676b-64b0-4165-88f1-366ef142fbcf";

  # Hibernate to (and resume from) the encrypted swap. The swap mapper is
  # already unlocked in the initrd by the entry above, so the systemd initrd
  # can find the hibernation image before mounting root. Used by the battery
  # protection in ../../modules/power.nix.
  boot.resumeDevice = "/dev/mapper/luks-58f3676b-64b0-4165-88f1-366ef142fbcf";

  # Auto-upgrade (../../modules/nix.nix) is tuned for always-on servers. On a
  # laptop that's off at 04:40, a persistent timer fires the missed run at
  # boot: before the network is up, so the flake fetch falls back to a stale
  # cached rev, and it then switches the live system while Plasma is starting
  # (KWin crash-looped at the login screen on 2026-11-18). So run in the
  # evening when the laptop is likely on, skip missed runs, and only stage new
  # generations for the next reboot instead of switching. Root fetches the
  # repo with a read-only deploy key at
  # /etc/ssh/deploy-keys/github-nixos-config (see README).
  system.autoUpgrade = {
    dates = "19:00";
    persistent = false;
    operation = "boot";
  };

  systemd.services.nixos-upgrade = {
    # A full rebuild is heavy; leave it for when we're plugged in.
    unitConfig.ConditionACPower = true;
    # Skip (rather than fail) when GitHub is unreachable, so an offline run
    # can't build from a stale cached flake and stage an older generation.
    serviceConfig.ExecCondition = "${pkgs.iputils}/bin/ping -c1 -W5 github.com";
  };

  # This value determines the NixOS release from which the default settings
  # for stateful data were taken. Do not change without reading the docs.
  system.stateVersion = "25.11";
}
