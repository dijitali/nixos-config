# Home Manager config for the phone: the Debian VM behind Android's Terminal
# app (arm64), where the user is always `droid`. Debian runs the system, so
# this is standalone Home Manager; see "Phone" in the README.
#
# Lighter than ./home.nix: terminal tools only, and no commit signing, since
# the VM can't use the YubiKeys.
{ config, pkgs, ... }:

{
  imports = [ ./common.nix ];

  home = {
    username = "droid";
    homeDirectory = "/home/droid";

    # Read the Home Manager release notes before changing.
    stateVersion = "26.05";

    packages = with pkgs; [
      curl
      gh
      gnumake
      helix
      jq
      nixd
      nixfmt
      openssh
      ripgrep
      tmux
      uv
      vim
      wget
    ];
  };

  targets.genericLinux = {
    # Pick up Nix's profile and data directories on a non-NixOS system.
    enable = true;
    # No graphical programs here, so skip the GPU driver setup.
    gpu.enable = false;
  };

  nix = {
    package = pkgs.nix;
    settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
  };

  # The Terminal app logs in as `droid`, whose login shell in Debian is bash, so
  # switch to zsh from there. Only login shells switch: typing `bash` still
  # gives bash, and if zsh is ever missing the terminal stays usable.
  programs.bash = {
    enable = true;
    initExtra = ''
      if shopt -q login_shell && [[ -x ${config.programs.zsh.package}/bin/zsh ]]; then
        exec ${config.programs.zsh.package}/bin/zsh -l
      fi
    '';
  };
}
