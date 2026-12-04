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
    # nixos-rebuild picks nixosConfigurations.<hostname> and has no fallback,
    # so name the configuration: upgrades keep working whatever the hostname.
    flake = "${flakeDir}#nixos";
    allowReboot = false;
    # Flake system: inputs are updated by main.sh. --upgrade would only add a
    # nix-channel --update of a channel this system does not use.
    upgrade = false;

    # Not on a calendar: see the timer below (`dates` is unused).
    persistent = false;

    # --no-reexec (also in the nix-switch alias): without it nixos-rebuild
    # first evaluates and builds config.system.build.nixos-rebuild of the new
    # configuration and re-executes itself from that: a second evaluation of
    # this flake (~1.1 s CPU and wall, its own nix process peaking at
    # ~300 MB) before the real one. The running system's nixos-rebuild
    # drives the build instead (a newer one takes over from the next switch,
    # or the next boot into the upgraded generation);
    # switch-to-configuration and the bootloader install still come from the
    # new system. Should a future nixpkgs ever need a newer nixos-rebuild to
    # build, one manual `nixos-rebuild boot` without the flag covers it.
    flags = [ "--impure" "--no-reexec" "-L" ];
  };

  # Checked once per boot, since any amount of time may have passed while the
  # PC was off, and after that only when an upgrade is due again: main.sh
  # lets one through 24 h after the last successful upgrade.
  # - 10 min after boot, after the login rush (Steam, Discord, Thunderbird).
  # - When it becomes due: after an upgrade, or when a check finds the last
  #   one too recent, main.sh schedules one check for that moment
  #   (nixos-upgrade-due.timer, wall clock, so a PC that sleeps instead of
  #   shutting down still checks once a day).
  # - A failed upgrade (or a failed `nix flake update`, e.g. no network yet)
  #   is retried an hour later until it succeeds (Restart= below).
  # - A run skipped because a game was running is started again by GameBoost
  #   when the game exits (/run/nixos-upgrade.deferred, see exit.sh).
  systemd.services.nixos-upgrade.startAt = lib.mkForce [ ];
  systemd.timers.nixos-upgrade = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = "10min";
  };

  systemd.services.nixos-upgrade = {
    path = [ pkgs.nix pkgs.git ];

    serviceConfig = {
      # Builds run in-process as root, inside this unit's cgroup, so the idle
      # slice (see maintenance.nix) covers every compiler/substituter it spawns.
      Slice = "background.slice";
      IOSchedulingClass = "idle";

      # Gates and `nix flake update` both live in main.sh. Exit 1 = quiet
      # skip, exit 255 = failed (retried below).
      ExecCondition = lib.getExe upgradeGate;
      Restart = "on-failure";
      RestartSec = "1h";
      # Runs in the checkout. dotfiles.flakeDir also falls back to the running
      # system's value (/etc/dotfiles/flake-dir), so it stays the same path
      # in the upgraded system either way.
      WorkingDirectory = flakeDir;
    };

    # No preStart: main.sh updates the flake, and only when an upgrade is due.

    # The saved flake.lock lets main.sh skip a run whose inputs are identical.
    # Saved only here, after a successful upgrade, so a failed one is retried.
    postStart = ''
      printf '%(%s)T\n' -1 > ${stamp}.tmp
      mv ${stamp}.tmp ${stamp}
      ${lib.getExe upgradeGate} schedule-next
      cp ${flakeDir}/flake.lock /var/lib/nixos-upgrade.lock.tmp && mv /var/lib/nixos-upgrade.lock.tmp /var/lib/nixos-upgrade.lock
    '';
  };
}
