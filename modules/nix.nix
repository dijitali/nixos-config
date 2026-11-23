# Nix daemon settings, garbage collection and flake-based auto-upgrade.
{ config, lib, ... }:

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
    system.autoUpgrade = {
      enable = true;
      flake = "git+ssh://git@github-nixos-config/dijitali/nixos-config";
      flags = [ "--refresh" ];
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
  };
}
