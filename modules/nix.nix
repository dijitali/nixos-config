# Nix daemon settings, garbage collection and flake-based auto-upgrade.
{
  config,
  lib,
  pkgs,
  ...
}:

{
  nix.settings = {
    # Restrict who may talk to the Nix daemon (build/substitute) to wheel.
    allowed-users = [ "@wheel" ];
    # Flakes + the new CLI are required to build this configuration.
    experimental-features = [
      "nix-command"
      "flakes"
    ];
  };

  nix.optimise.automatic = true;
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  # Auto-upgrade from the flake on GitHub. Because the flake is pinned by
  # flake.lock, upgrades only move when you run `nix flake update` and push;
  # this rebuilds against whatever is committed there.
  #
  # The repo is private, so it's fetched over SSH via the same per-repo host
  # alias scheme as the private site inputs (see flake.nix): on the servers,
  # root's `Match localuser root host github-*` block (modules/server.nix)
  # maps github-nixos-config to its read-only deploy key.
  #
  # With `flake` set, nixpkgs' module already passes `--refresh` (re-fetch the
  # flake rather than trusting Nix's cached copy), so no extra flags are needed.
  system.autoUpgrade = {
    enable = true;
    flake = "git+ssh://git@github-nixos-config/dijitali/nixos-config";
    # `upgrade` (default true) adds `--upgrade`, which tells nixos-rebuild to
    # run `nix-channel --update` first. A flake build doesn't use channels, so
    # the flag does nothing here except log two warnings each run; versions
    # move only via flake.lock commits.
    upgrade = false;
  };

  # The auto-upgrade fetches flake inputs as root, and Nix keeps a bare git
  # repo per input URL under /root/.cache/nix/gitv3 that each fetch adds to and
  # nothing prunes (nix.gc only collects the store). Where `/` is a tmpfs (the
  # impermanent servers, modules/impermanence.nix) that would eventually fill
  # it, so there, before an upgrade, delete the whole of /root/.cache/nix once
  # it passes 200 MiB. Everything in it is cache that the upgrade re-fetches,
  # so deleting it whole is fine, and safer than age-based pruning, which would
  # leave the git repos corrupt. Guarded on a tmpfs root because on a disk-backed
  # root (the laptop) the cache is harmless and worth keeping.
  systemd.services.nixos-upgrade.preStart =
    lib.mkIf (config.system.autoUpgrade.enable && config.fileSystems."/".fsType == "tmpfs")
      ''
        cache=/root/.cache/nix
        if [ -d "$cache" ] && [ "$(${pkgs.coreutils}/bin/du -sm "$cache" | ${pkgs.coreutils}/bin/cut -f1)" -gt 200 ]; then
          echo "Clearing $cache (over 200 MiB)"
          ${pkgs.coreutils}/bin/rm -rf "$cache"
        fi
      '';
}
