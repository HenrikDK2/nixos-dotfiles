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

  nix.daemonCPUSchedPolicy = "batch";
  nix.daemonIOSchedClass = "idle";

  systemd.services.logrotate.startAt = lib.mkForce "daily";
  systemd.timers.logrotate.timerConfig = {
    Persistent = true;
    RandomizedDelaySec = "1h";
  };
  systemd.services.logrotate-checkconf.enable = false;

  services.journald.settings.Journal = {
    SystemMaxUse = "256M";
    SystemMaxFileSize = "32M";
    MaxRetentionSec = "1month";
  };

  system.stateVersion = "26.11";
}
