{ inputs, lib, pkgs, ... }:

{
  imports = [ inputs.stilra.nixosModules.stilra ];

  # stilra-profile looks perf up in linuxPackages.
  nixpkgs.overlays = [
    (final: prev: {
      linuxPackages = prev.linuxPackages // { inherit (final) perf; };
    })
  ];

  programs.stilra.enable = true;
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
}
