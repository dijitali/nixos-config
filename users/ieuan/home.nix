# Home Manager config for the laptop. What it shares with the phone
# (./droid.nix) is in ./common.nix.
{ config, pkgs, ... }:

{
  imports = [ ./common.nix ];

  # Home Manager needs a bit of information about you and the paths it should
  # manage.
  home = {
    username = "ieuan";
    homeDirectory = "/home/ieuan";
  };

  # This value determines the Home Manager release that your configuration is
  # compatible with. This helps avoid breakage when a new Home Manager release
  # introduces backwards incompatible changes.
  #
  # You should not change this value, even if you update Home Manager. If you do
  # want to update the value, then make sure to first check the Home Manager
  # release notes.
  home.stateVersion = "25.11"; # Please read the comment before changing.

  # The home.packages option allows you to install Nix packages into your
  # environment.
  home.packages = [
    (pkgs.writeShellScriptBin "git-ssh-signing-key" ''
      serials=$(${pkgs.yubikey-manager}/bin/ykman list --serials 2>/dev/null)
      if echo "$serials" | grep -qx 25305658; then
        key=${config.home.homeDirectory}/.ssh/id_ed25519_sk_yka
      elif echo "$serials" | grep -qx 25440569; then
        key=${config.home.homeDirectory}/.ssh/id_ed25519_sk_ykc
      else
        key=${config.home.homeDirectory}/.ssh/id_ed25519
      fi
      # defaultKeyCommand must return a literal key, and git can only sign
      # with a literal key via the agent — so load it on demand if missing.
      if ! ${pkgs.openssh}/bin/ssh-add -L 2>/dev/null | grep -qF "$(awk '{print $2}' "$key.pub")"; then
        ${pkgs.openssh}/bin/ssh-add -q "$key" 2>/dev/null
      fi
      echo "key::$(cat "$key.pub")"
    '')
  ];

  xdg.autostart.entries.signal-desktop = {
    name = "Signal Desktop";
    exec = "/run/current-system/sw/bin/signal-desktop";
    type = "Application";
  };

  programs = {
    git = {
      signing = {
        format = "ssh";
        signByDefault = true;
      };
      settings.gpg.ssh.defaultKeyCommand = "git-ssh-signing-key";
    };

    zsh.shellAliases.code = "codium";

    ssh.settings = {
      yubikey-a = {
        match = ''exec "ykman list --serials 2>/dev/null | grep -qx 25305658"'';
        identityFile = "~/.ssh/id_ed25519_sk_yka";
      };
      yubikey-c = {
        match = ''exec "ykman list --serials 2>/dev/null | grep -qx 25440569"'';
        identityFile = "~/.ssh/id_ed25519_sk_ykc";
      };
    };
  };

  # Home Manager can also manage your environment variables through
  # 'home.sessionVariables'. These will be explicitly sourced when using a
  # shell provided by Home Manager. If you don't want to manage your shell
  # through Home Manager then you have to manually source 'hm-session-vars.sh'
  # located at either
  #
  #  ~/.nix-profile/etc/profile.d/hm-session-vars.sh
  #
  # or
  #
  #  ~/.local/state/nix/profiles/profile/etc/profile.d/hm-session-vars.sh
  #
  # or
  #
  #  /etc/profiles/per-user/ieuan/etc/profile.d/hm-session-vars.sh
  #
  home.sessionVariables = {
    # EDITOR = "emacs";
    UV_PYTHON_DOWNLOADS = "never";
    UV_PYTHON = "/run/current-system/sw/bin/python3.14";
  };
}
