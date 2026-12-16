{ inputs, lib, pkgs, config, ... }:

{
  imports = [ inputs.stilra.nixosModules.stilra ];

  config = lib.mkIf (lib.elem "stilra" config.profiles) {
    nixpkgs.overlays = [
      (final: prev: {
        linuxPackages = prev.linuxPackages // { inherit (final) perf; };
      })
    ];

    systemd.services.gameboost.environment.GAMEBOOST_DESKTOP = "stilra";

    programs.stilra.enable = true;
    programs.stilra.sambaAdmin.enable = config.services.samba.enable;
    services.stilra.greeter.enable = true;
    services.displayManager.defaultSession = "stilra";

    systemd.services."user@".serviceConfig.Delegate = "cpu cpuset memory pids";

    # Unlock once per login: gcr-ssh-agent (socket-activated) keeps the key
    # loaded after the first askpass prompt; AddKeysToAgent adds it on first use.
    programs.ssh.startAgent = false;
    services.gnome.gcr-ssh-agent.enable = true;
    programs.ssh.extraConfig = ''
      Host *
        AddKeysToAgent yes
    '';
    # Login shells, and the systemd user manager (inherited by the graphical
    # session, launchers and anything started from them).
    environment.extraInit = ''
      if [ -n "$XDG_RUNTIME_DIR" ]; then
        export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/gcr/ssh"
      fi
    '';
    environment.etc."environment.d/60-ssh-auth-sock.conf".text = ''
      SSH_AUTH_SOCK=''${XDG_RUNTIME_DIR}/gcr/ssh
    '';

    programs.ssh.enableAskPassword = true;
    programs.ssh.askPassword = lib.mkForce (toString (pkgs.writeShellScript "desktop-ssh-askpass" ''
      if [ "''${XDG_CURRENT_DESKTOP:-}" = wm ] && [ -x /run/current-system/sw/bin/stilra-ssh-askpass ]; then
        exec /run/current-system/sw/bin/stilra-ssh-askpass "$@"
      fi
      exec ${pkgs.kdePackages.ksshaskpass}/bin/ksshaskpass "$@"
    ''));
  };
}
