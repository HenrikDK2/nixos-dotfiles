{ config, lib, pkgs, inputs, ... }:

let
  inherit (config.dotfiles) flakeDir;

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
    # Named explicitly: nixos-rebuild otherwise looks up the hostname, with no fallback.
    flake = "${flakeDir}#nixos";
    allowReboot = false;
    # main.sh updates the inputs; --upgrade would only update an unused channel.
    upgrade = false;

    # Scheduled by the timer below, not `dates`.
    persistent = false;

    # --no-reexec skips a second evaluation (~1.1 s, ~300 MB). If a future nixpkgs
    # needs a newer nixos-rebuild, run `nixos-rebuild boot` once without it.
    flags = [ "--impure" "--no-reexec" "-L" ];
  };

  # Runs 10 min after boot (past the login rush), then when main.sh's
  # nixos-upgrade-due.timer says 24 h have passed; GameBoost reruns deferred runs.
  systemd.services.nixos-upgrade.startAt = lib.mkForce [ ];
  systemd.timers.nixos-upgrade = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = "10min";
  };

  systemd.services.nixos-upgrade = {
    path = [ pkgs.nix pkgs.git ];

    serviceConfig = {
      # Builds run in this unit's cgroup, so the idle slice covers them too.
      Slice = "background.slice";
      IOSchedulingClass = "idle";

      # main.sh gates and runs `nix flake update`. Exit 1 = skip, 255 = failed (retried).
      ExecCondition = lib.getExe upgradeGate;
      Restart = "on-failure";
      RestartSec = "1h";
      WorkingDirectory = flakeDir;
    };

    # Saved flake.lock lets main.sh skip unchanged inputs; only after success, so failures retry.
    postStart = ''
      printf '%(%s)T\n' -1 > ${stamp}.tmp
      mv ${stamp}.tmp ${stamp}
      ${lib.getExe upgradeGate} schedule-next
      cp ${flakeDir}/flake.lock /var/lib/nixos-upgrade.lock.tmp && mv /var/lib/nixos-upgrade.lock.tmp /var/lib/nixos-upgrade.lock
    '';
  };
}
