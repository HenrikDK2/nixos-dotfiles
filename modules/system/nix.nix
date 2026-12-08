{ lib, ... }:

{
  nixpkgs.config.allowUnfree = true;

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];

    max-jobs = "auto";
    cores = 0;
  };

  # Only yields within nix-daemon's cgroup; GameBoost sets builds.slice to idle
  # during games. The I/O class only affects SATA disks.
  nix.daemonCPUSchedPolicy = "batch";
  nix.daemonIOSchedClass = "idle";

  # Only rotates wtmp/btmp; daily is plenty. Config is checked at build time.
  systemd.services.logrotate.startAt = lib.mkForce "daily";
  systemd.timers.logrotate.timerConfig = {
    Persistent = true;
    RandomizedDelaySec = "1h";
  };
  systemd.services.logrotate-checkconf.enable = false;

  # Smaller journal: less journald memory, faster journalctl.
  services.journald.settings.Journal = {
    SystemMaxUse = "256M";
    SystemMaxFileSize = "32M";
    MaxRetentionSec = "1month";
  };

  system.stateVersion = "26.11";
}
