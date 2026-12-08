{ config, flakePkgs, host, lib, ... }:

{
  boot.kernelPackages = flakePkgs.linux-cachyos-latest-lto-x86_64-v3;
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.memtest86.enable = true;

  # Any key stops the countdown.
  boot.loader.timeout = 1;

  # Skips probe-bcache on every block device.
  boot.bcache.enable = false;

  # Appended after kernelParams, so it overrides quiet's level.
  boot.consoleLogLevel = 3;

  boot.kernelParams = [
    "debugfs=off"                   # hardening
    "vsyscall=none"                 # no legacy vsyscall
    "split_lock_detect=off"         # avoid split-lock penalties
    "rfkill.default_state=1"        # radios start unblocked
    "rfkill.master_switch_mode=2"   # restore radio state on unblock
    # GPU params: hardware/gpu.nix
    "nowatchdog"                    # no kernel watchdog
    "nmi_watchdog=0"                # no NMI lockup detector
    "module_blacklist=iTCO_wdt"     # no Intel TCO watchdog

    # Boot and per-event overhead
    "quiet"                         # skips ~150 fbcon status lines; remove in boot editor (e) to debug
    "kfence.sample_interval=0"      # no KFENCE sampling
    "audit=0"                       # audit unused
    "cgroup_disable=pressure"       # no per-cgroup PSI on context switch; global /proc/pressure stays
    "cgroup.memory=nokmem,nosocket" # MemoryHigh counts page cache and anon, not slab
    "sysctl.vm.mem_profiling=never" # nixpkgs enables alloc profiling (~0.2% RAM); Arch doesn't

    "preempt=full"                  # full preemption for latency
    # threadirqs: latency.nix
  ]

  ++ lib.optionals (!host.isLaptop) [
    "libahci.ignore_sss=1"          # spin up all SATA drives at once
  ];

  # Hardware watchdogs
  boot.blacklistedKernelModules = [
    "iTCO_wdt"
    "iTCO_vendor_support"
    "sp5100_tco"                    # AMD chipset watchdog
  ];

  systemd.settings.Manager = {
    DefaultTimeoutStopSec = "10s";

    RuntimeWatchdogSec = "0";
    RebootWatchdogSec = "0";
    KExecWatchdogSec = "0";
    WatchdogDevice = "";

    # nixpkgs default; runs two BPF programs per packet per cgroup level, unread.
    DefaultIPAccounting = false;
  };

  # Both just start an idle shell at boot; re-enabled once they have work.
  systemd.services.post-boot.enable = lib.mkIf
    (with config.powerManagement; bootCommands == "" && powerUpCommands == "" && powerDownCommands == "")
    false;
  systemd.services.linger-users.enable = lib.mkIf
    (lib.all (u: u.linger == null) (lib.attrValues config.users.users))
    false;

  # Desktop performance governor. Not cpuFreqGovernor: its cpupower is rebuilt
  # locally on every kernel update (no binary cache).
  systemd.services.cpu-governor = lib.mkIf (!host.isLaptop) {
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
