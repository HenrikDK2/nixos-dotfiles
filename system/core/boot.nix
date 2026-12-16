
{ config, lib, pkgs, ... }:

{
  boot.kernelPackages = pkgs.linux-cachyos-latest-lto-x86_64-v3;
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.memtest86.enable = true;

  boot.loader.timeout = 1;

  boot.bcache.enable = false;

  boot.consoleLogLevel = 3;

  boot.kernelParams = [
    "debugfs=off"
    "vsyscall=none"
    "split_lock_detect=off"
    "rfkill.default_state=1"
    "rfkill.master_switch_mode=2"
    "nowatchdog"
    "nmi_watchdog=0"
    "module_blacklist=iTCO_wdt"

    "quiet"
    "kfence.sample_interval=0"
    "audit=0"
    "cgroup_disable=pressure"
    "cgroup.memory=nokmem,nosocket"
    "sysctl.vm.mem_profiling=never"

    "preempt=full"
    "libahci.ignore_sss=1"
  ];

  boot.blacklistedKernelModules = lib.optionals (!config.host.bluetooth) [
    "btusb"
    "bluetooth"
  ] ++ [
    "iTCO_wdt"
    "iTCO_vendor_support"
    "sp5100_tco"
  ];

  systemd.settings.Manager = {
    DefaultTimeoutStopSec = "10s";

    RuntimeWatchdogSec = "0";
    RebootWatchdogSec = "0";
    KExecWatchdogSec = "0";
    WatchdogDevice = "";

    DefaultIPAccounting = false;
  };

  # /tmp is on disk: start each boot empty, and drop the nix develop
  # directories that leak there before /tmp's own 10-day limit.
  boot.tmp.cleanOnBoot = true;
  systemd.tmpfiles.rules = [ "e /tmp/nix-develop-* - - - 1d" ];

  fileSystems."/".options = [ "noatime" ];

  systemd.services.post-boot.enable = false;
  systemd.services.linger-users.enable = false;

  # Opt-in; nixpkgs replaced services.scx with scx-loader. Both packages are
  # on cache.nixos.org.
  services.scx-loader = lib.mkIf config.host.scx.enable {
    enable = true;
    config.default_sched = config.host.scx.scheduler;
  };

  # A oneshot instead of powerManagement.cpuFreqGovernor, which builds cpupower from the CachyOS kernel source.
  systemd.services.cpu-governor = lib.mkIf (config.host.formFactor == "desktop") {
    description = "CPU frequency governor: performance";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    unitConfig.ConditionPathExists = "/sys/devices/system/cpu/cpufreq";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
        echo performance > "$g" || true
      done
    '';
  };
}
