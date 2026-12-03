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

  # Unattended Nix work runs in background.slice (maintenance.nix); builds
  # started by hand (nix build, nix shell) don't compete with the desktop or
  # a game either. The I/O class only matters on SATA disks.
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
