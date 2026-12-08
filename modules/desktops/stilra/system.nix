{ config, inputs, host, lib, pkgs, ... }:

{
  imports = [ inputs.stilra.nixosModules.stilra ];

  config = lib.mkIf host.isStilra {
    programs.stilra.enable = true;
    # Let the user manager enforce CPU sets on Paseo and its agent processes.
    systemd.services."user@".serviceConfig.Delegate = "cpu cpuset memory pids";
    programs.ssh.enableAskPassword = true;
    programs.ssh.askPassword = lib.mkForce (toString (pkgs.writeShellScript "desktop-ssh-askpass" ''
      if [ "''${XDG_CURRENT_DESKTOP:-}" = wm ] && [ -x /run/current-system/sw/bin/stilra-ssh-askpass ]; then
        exec /run/current-system/sw/bin/stilra-ssh-askpass "$@"
      fi
      exec ${pkgs.kdePackages.ksshaskpass}/bin/ksshaskpass "$@"
    ''));
    # If it fails to start, set false from a text console (Ctrl+Alt+F2) for SDDM.
    services.stilra.greeter.enable = true;

    services.displayManager = {
      defaultSession = "stilra";
      # SDDM fallback when the greetd greeter is off.
      sddm = lib.mkIf (!(config.services.stilra.greeter.enable or false)) {
        enable = true;
        wayland.enable = true;
        settings.Users.RememberLastSession = false;
      };
    };
  };
}
