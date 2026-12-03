{ inputs, helpers, lib, ... }:

{
  imports = lib.flatten [
    /etc/nixos/hardware-configuration.nix
    (helpers.importAll ../home/users)
    (helpers.importAll ./services)
    (helpers.importAll ./modules)
  ];

  nixpkgs.config.allowUnfree = true;

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];

    # Maximum available build parallelism
    max-jobs = "auto";
    cores = 0;

    # Binary cache
    extra-substituters = [
      "https://nixos-x86-64-v3-repo.cachix.org"
    ];

    extra-trusted-public-keys = [
      "nixos-x86-64-v3-repo.cachix.org-1:5cNXpGpvFb1eY+WXd9Sm8wdBlU84lhyy8AWI5F1ySJs="
    ];
  };

  # Garbage collection
  # Weekly in effect: checked daily, and run once the last run is a week old
  # and no game is active (gameboost/maintenance.nix).
  nix.gc = {
    automatic = true;
    dates = "daily";
    options = "--delete-older-than 14d";
  };

  # Unattended Nix work (auto-upgrade, GC, store optimise) runs in an
  # idle-priority slice so it only uses CPU that the desktop are not using.
  systemd.slices.background = {
    description = "Idle-priority background maintenance";
    sliceConfig = {
      CPUWeight = "idle";
      # Reclaim within the slice first instead of evicting the desktop's and
      # Steam's page cache. Throttles, never kills. Counts anonymous memory
      # too, so it is an absolute size that an evaluation (1.5-3 GB) still
      # fits in on any machine; a percentage would throttle it on 8 GB.
      MemoryHigh = "4G";
    };
  };

  # Builds started by hand (nix build, nix shell) don't compete with the
  # desktop or a game either. The I/O class only matters on SATA disks.
  nix.daemonCPUSchedPolicy = "batch";
  nix.daemonIOSchedClass = "idle";

  systemd.services.nix-gc.serviceConfig = {
    Slice = "background.slice";
    IOSchedulingClass = "idle";
  };

  # Deduplicate the store in a background run right after each weekly GC
  # (nix-gc starts it, see gameboost/maintenance.nix), not during every build
  # and download (auto-optimise-store). No timer of its own: the
  # nix-optimise unit exists whenever Nix is enabled.
  nix.optimise.automatic = false;

  systemd.services.nix-optimise.serviceConfig.Slice = "background.slice";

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
