# Home Manager settings shared by the laptop (./home.nix) and the phone
# (./droid.nix): shell, git and SSH. Anything that needs a desktop, a YubiKey
# or NixOS itself belongs in ./home.nix.
{ config, ... }:

{
  programs = {
    # Let Home Manager install and manage itself.
    home-manager.enable = true;

    git = {
      enable = true;
      settings = {
        user = {
          name = "Ieuan Jenkins";
          email = "hi@ieuan.net";
        };
        credential = {
          helper = "cache";
        };
        core = {
          excludesfile = "${config.home.homeDirectory}/.gitignore";
          editor = "vim";
        };
        github = {
          user = "dijitali";
        };
        alias = {
          prettylog = "log --graph --pretty=format:'%Cred%h%Creset -%C(yellow)%d%Creset %s %Cgreen(%cr) %C(bold blue)<%an>%Creset' --abbrev-commit --date=relative";
        };
        color = {
          ui = true;
        };
        init = {
          defaultBranch = "main";
        };
        gpg.ssh.allowedSignersFile = "${config.home.homeDirectory}/.ssh/allowed_signers";
      };
    };

    direnv = {
      enable = true;
      nix-direnv.enable = true;
      silent = true;
    };

    zsh = {
      enable = true;
      autosuggestion.enable = true;
      syntaxHighlighting.enable = true;
      shellAliases = {
        cz = "uv tool run --from commitizen cz";
      };
      history = {
        expireDuplicatesFirst = true;
        extended = true;
        ignoreAllDups = true;
        ignoreSpace = true;
        share = true;
        size = 100000;
      };
    };

    fzf = {
      enable = true;
      enableZshIntegration = true;
    };

    ssh = {
      enable = true;
      # Opt out of Home Manager's default "*" block so the one below is the
      # only wildcard config.
      enableDefaultConfig = false;
      settings = {
        "*" = {
          addKeysToAgent = "yes";
          serverAliveInterval = 60;
          controlMaster = "auto";
          controlPath = "~/.ssh/sockets/%r@%h:%p";
          controlPersist = "10m";
          identitiesOnly = true;
          identityFile = "~/.ssh/id_ed25519";
        };
        github = {
          hostname = "github.com";
          user = "git";
        };
        # Per-repo aliases used by nixos-config's private site-repo inputs
        # (git@github-<repo>); with your own key, they're just github.com.
        "github-*" = {
          hostname = "github.com";
          user = "git";
        };
        # Hetzner web server. Its host key is generated in vps-config's OpenTofu
        # and pinned in known_hosts under this name only. Applies when the
        # destination is the short name or its Tailscale FQDN; to connect by IP
        # use `ssh -o HostName=<ip> jenkosrv-fsn1-3`.
        "jenkosrv-fsn1-3 jenkosrv-fsn1-3.*" = {
          hostKeyAlias = "jenkosrv-fsn1-3";
          user = "ieuan";
        };
      };
    };
  };

  # Home Manager is pretty good at managing dotfiles. The primary way to manage
  # plain files is through 'home.file'.
  home.file = {
    ".ssh/allowed_signers".text = ''
      hi@ieuan.net sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIEo+YmeZF08PM0Ojvt6hIUgkaxzHrdc7GUZS+UpEuoxvAAAABHNzaDo=
      hi@ieuan.net sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIDlEPzSf59qfPwZRF5r5RzZ33DJR69U9xMyvu3yJrEcFAAAABHNzaDo=
      hi@ieuan.net ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICd3qvLJCEGwvZLWl5dUXI/WAV9a7DDTYa+NlDA9Yjeo
    '';
    ".ssh/sockets/.keep".text = "";
  };
}
