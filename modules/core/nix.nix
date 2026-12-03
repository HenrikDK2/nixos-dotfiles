{ lib, ... }:

{
  nixpkgs.config.allowUnfree = true;

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];

    # Maximum available build parallelism
    max-jobs = "auto";
    cores = 0;

    # The x86-64-v3 binary cache is added by nixos-x86-64-v3-repo's module.
  };

  # Unattended Nix work runs in background.slice (maintenance.nix). Builds
  # started by hand run in nix-daemon's cgroup, which GameBoost puts in a
  # top-level builds.slice; that competes with the desktop's user.slice at
  # equal weight: SCHED_BATCH only yields to other tasks in the same cgroup,
  # not across slices. During a game, GameBoost sets CPUWeight=idle on
  # builds.slice, so builds get only the CPU time the game leaves free. The
  # I/O class only matters on SATA disks.
  nix.daemonCPUSchedPolicy = "batch";
  nix.daemonIOSchedClass = "idle";

  # logrotate only rotates wtmp and btmp here (monthly, once over 1 MB), so a
  # daily check is plenty (upstream's own timer), not hourly. Its config is
  # still checked when the system is built, not again at every boot.
  systemd.services.logrotate.startAt = lib.mkForce "daily";
  systemd.timers.logrotate.timerConfig = {
    Persistent = true;
    RandomizedDelaySec = "1h";
  };
  systemd.services.logrotate-checkconf.enable = false;

  # A smaller journal maps less memory in journald and keeps journalctl fast.
  services.journald.settings.Journal = {
    SystemMaxUse = "256M";
    SystemMaxFileSize = "32M";
    MaxRetentionSec = "1month";
  };

  system.stateVersion = "26.11";
}
