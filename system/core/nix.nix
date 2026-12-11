{ lib, pkgs, ... }:

{
  nixpkgs.config.allowUnfree = true;

  environment.variables.NIX_REMOTE = "daemon";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];

    max-jobs = 1;
    cores = 0;
  };

  nix.daemonCPUSchedPolicy = "batch";
  nix.daemonIOSchedClass = "idle";

  systemd.slices.builds.sliceConfig = {
    CPUAccounting = true;
    CPUWeight = 20;
    CPUQuotaPeriodSec = "10ms";

    MemoryAccounting = true;
    MemoryHigh = "50%";
    MemoryMax = "75%";
    MemorySwapMax = 0;

    IOAccounting = true;
    IOWeight = 20;
  };

  # Calculate the CPU quota from the machine's logical CPU count.
  systemd.services.nix-build-limits = {
    description = "Configure dynamic Nix build resource limits";

    wantedBy = [ "multi-user.target" ];
    before = [ "nix-daemon.service" ];
    requires = [ "builds.slice" ];
    after = [ "builds.slice" ];

    path = [
      pkgs.coreutils
      pkgs.systemd
    ];

    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };

    script = ''
      total="$(nproc --all)"
      quota=$((total * 50))

      systemctl set-property --runtime builds.slice \
        CPUQuota="$quota%"
    '';
  };

  systemd.services.nix-daemon = {
    requires = [ "nix-build-limits.service" ];
    after = [ "nix-build-limits.service" ];

    serviceConfig.Slice = "builds.slice";
  };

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
