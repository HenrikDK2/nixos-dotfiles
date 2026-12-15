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

    programs.ssh.enableAskPassword = true;
    programs.ssh.askPassword = lib.mkForce (toString (pkgs.writeShellScript "desktop-ssh-askpass" ''
      if [ "''${XDG_CURRENT_DESKTOP:-}" = wm ] && [ -x /run/current-system/sw/bin/stilra-ssh-askpass ]; then
        exec /run/current-system/sw/bin/stilra-ssh-askpass "$@"
      fi
      exec ${pkgs.kdePackages.ksshaskpass}/bin/ksshaskpass "$@"
    ''));
  };
}
