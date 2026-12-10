{ config, lib, pkgs, inputs, ... }:

let
  flakeDir = "/home/henrik/nixos";

  stamp = "/var/lib/generation-stamp";

  upgradeGate = pkgs.writeShellApplication {
    name = "nixos-upgrade-gate";
    bashOptions = [ ];
    runtimeInputs = [ pkgs.coreutils pkgs.diffutils pkgs.nix pkgs.git pkgs.systemd ];
    text = builtins.replaceStrings
      [ "@flakeDir@" ]
      [ flakeDir ]
      (builtins.readFile ./main.sh);
  };
in
{
  system.autoUpgrade = {
    enable = true;
    operation = "boot";
    flake = "${flakeDir}#nixos";
    allowReboot = false;
    upgrade = false;

    persistent = false;

    flags = [ "--impure" "--no-reexec" "-L" ];
  };

  systemd.services.nixos-upgrade.startAt = lib.mkForce [ ];
  systemd.timers.nixos-upgrade = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = "10min";
  };

  systemd.services.nixos-upgrade = {
    path = [ pkgs.nix pkgs.git ];

    serviceConfig = {
      Slice = "background.slice";
      IOSchedulingClass = "idle";

      ExecCondition = lib.getExe upgradeGate;
      Restart = "on-failure";
      RestartSec = "1h";
      WorkingDirectory = flakeDir;
    };

    postStart = ''
      printf '%(%s)T\n' -1 > ${stamp}.tmp
      mv ${stamp}.tmp ${stamp}
      ${lib.getExe upgradeGate} schedule-next
      cp ${flakeDir}/flake.lock /var/lib/nixos-upgrade.lock.tmp && mv /var/lib/nixos-upgrade.lock.tmp /var/lib/nixos-upgrade.lock
    '';
  };
}
