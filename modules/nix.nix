# Nix daemon settings, garbage collection and flake-based auto-upgrade.
{
  config,
  lib,
  pkgs,
  ...
}:

{
  options.deployKeys.directory = lib.mkOption {
    type = lib.types.str;
    default = "/etc/ssh/deploy-keys";
    description = ''
      Directory holding root's read-only GitHub deploy keys, one private key
      per repo named after its host alias (e.g. `github-nixos-config`).
    '';
  };

  config = {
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
    # alias scheme as the private site inputs (see flake.nix), using root's
    # deploy key for github-nixos-config (below).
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

    # Private flake inputs, and this flake itself (auto-upgrade), are fetched
    # over SSH via per-repo host aliases (git@github-<repo>, see flake.nix).
    # For root, one block covers them all: `%n` is the alias as written, which
    # names that repo's read-only deploy key in deployKeys.directory.
    # `localuser` (not `user`, which matches the remote login, always `git`)
    # keeps interactive users' own keys unaffected. With HostName set,
    # known_hosts is checked against github.com, whose key is pinned
    # (https://api.github.com/meta).
    programs.ssh = {
      extraConfig = ''
        Match localuser root host github-*
          HostName github.com
          User git
          IdentityFile ${config.deployKeys.directory}/%n
          IdentitiesOnly yes
      '';
      knownHosts.github = {
        hostNames = [ "github.com" ];
        publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
      };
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
  };
}
