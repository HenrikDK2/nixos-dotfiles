{ config, inputs, lib, pkgs, ... }:

{
  imports = [ inputs.stilra.nixosModules.stilra ];

  config = lib.mkIf (config.dotfiles.desktop == "stilra") {
    # The pinned Stilra profiler still looks up perf in linuxPackages.
    # Remove this overlay once Stilra uses pkgs.perf directly.
    nixpkgs.overlays = [
      (final: prev: {
        linuxPackages = prev.linuxPackages // { inherit (final) perf; };
      })
    ];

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
    # Stilra's own greetd login screen. If it ever fails to start, log in
    # on a text console (Ctrl+Alt+F2) and set this to false to return to SDDM.
    services.stilra.greeter.enable = true;

    services.displayManager = {
      defaultSession = "stilra";
      # Use SDDM to start Stilra if its greetd greeter is disabled.
      sddm = lib.mkIf (!(config.services.stilra.greeter.enable or false)) {
        enable = true;
        wayland.enable = true;
        settings.Users.RememberLastSession = false;
      };
    };
  };
}
