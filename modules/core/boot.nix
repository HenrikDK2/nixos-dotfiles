
{ config, pkgs, lib, ... }:

{
  boot.kernelPackages = pkgs.linux-cachyos-latest-lto-x86_64-v3;
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;
  boot.kernelModules = [ "ntsync" ];
  boot.loader.systemd-boot.memtest86.enable = true;

  # 5 s by default. The menu still shows, for 1 s; press any key to stop the
  # countdown.
  boot.loader.timeout = 1;

  # probe-bcache runs for every block device, in the initrd and after.
  boot.bcache.enable = false;

  # Emitted as loglevel=3 after kernelParams, so it wins over quiet's level.
  boot.consoleLogLevel = 3;

  # Disable kernel watchdogs
  boot.kernelParams = [
    "debugfs=off"                   # Disable mounting of debugfs (kernel debugging filesystem) for security/hardening
    "vsyscall=none"                 # Disable legacy vsyscall interface; improves security by preventing old syscall mechanisms
    "split_lock_detect=off"         # Disable split-lock detection (avoids performance penalties or crashes on CPUs supporting this feature)
    "rfkill.default_state=1"        # Set wireless device killswitch state to enabled by default (allows radios to start enabled)
    "rfkill.master_switch_mode=2"   # Configure rfkill master switch behavior; mode 2 controls how hardware/software radio blocks interact
    "amdgpu.msi=1"                  # Enable Message Signaled Interrupts (MSI) for AMD GPUs; can improve interrupt handling/stability
    "nvidia.NVreg_EnableMSI=1"      # Enable MSI interrupts for NVIDIA drivers; may improve GPU interrupt performance/stability
    "nowatchdog"                    # Disable kernel watchdog timers
    "nmi_watchdog=0"                # Disable the NMI watchdog (hardware-based kernel lockup detector)
    "module_blacklist=iTCO_wdt"     # Prevent loading Intel TCO watchdog driver module

    # Boot and per-event overhead
    "quiet"                         # systemd prints only failures instead of ~150 synchronous status lines drawn by fbcon; journalctl -b keeps all. Remove once in the boot menu's editor (e) to debug a boot
    "kfence.sample_interval=0"      # No KFENCE pool or sampling timer; a no-op if the kernel lacks CONFIG_KFENCE
    "audit=0"                       # Nothing uses audit; this makes it definitive
    "cgroup_disable=pressure"       # No per-cgroup PSI updates on every context switch; /proc/pressure stays. systemd-oomd is off, and systemd's MemoryPressureWatch falls back to the global file
    "cgroup.memory=nokmem,nosocket" # Don't charge slab objects and socket buffers to cgroups; background.slice's MemoryHigh then counts page cache and anonymous memory, not dentries/inodes
    "sysctl.vm.mem_profiling=never" # nixpkgs builds kernels with memory-allocation profiling on (a tag counter per allocation, page_ext ~0.2% of RAM, slab obj_ext); CachyOS and Arch leave it off. /proc/allocinfo stops reporting

    # Gaming latency optimizations
    "preempt=full"                  # Request full kernel preemption; may improve scheduling responsiveness, with possible throughput overhead
    # threadirqs: latency.threadIrqs in latency.nix
  ]

  # Desktops only: laptops keep HDMI/DP audio from an AMD GPU, and staggered
  # spin-up handling only matters for desktops with several SATA drives.
  ++ lib.optionals (config.dotfiles.hardware.formFactor != "laptop") [
    "libahci.ignore_sss=1"          # Ignore the AHCI staggered spin-up flag, so all SATA drives spin up at once (faster boot)
    "amdgpu.audio=0"                # Disable AMD GPU HDMI/DisplayPort audio support
  ];

  # Blacklist common Intel and AMD hardware watchdog drivers
  boot.blacklistedKernelModules = [
    "iTCO_wdt"
    "iTCO_vendor_support"
    "sp5100_tco"                    # AMD chipset watchdog
  ];

  # Disable systemd watchdog handling
  systemd.settings.Manager = {
    DefaultTimeoutStopSec = "10s";

    RuntimeWatchdogSec = "0";
    RebootWatchdogSec = "0";
    KExecWatchdogSec = "0";
    WatchdogDevice = "";

    # nixpkgs turns it on (mkDefault): two BPF programs per unit, run on every
    # packet at each cgroup level. Nothing here reads the counters.
    DefaultIPAccounting = false;
  };

  # Both only start a shell at every boot while they have nothing to do: no
  # powerManagement boot/power-up/power-down commands, no lingering users.
  # Each comes back by itself once its inputs are set.
  systemd.services.post-boot.enable = lib.mkIf
    (with config.powerManagement; bootCommands == "" && powerUpCommands == "" && powerDownCommands == "")
    false;
  systemd.services.linger-users.enable = lib.mkIf
    (lib.all (u: u.linger == null) (lib.attrValues config.users.users))
    false;

  # Desktop CPU performance governor
  # Keeps the CPU governor in performance mode to reduce frequency ramp-up delays.
  # Increases power consumption and heat; may reduce thermal boost headroom.
  # Set by this oneshot instead of powerManagement.cpuFreqGovernor, which
  # pulls in cpupower: built locally from the patched CachyOS kernel source
  # at every kernel update, as no binary cache has it.
  systemd.services.cpu-governor = lib.mkIf (config.dotfiles.hardware.formFactor != "laptop") {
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

  # Mesa RADV Vulkan optimizations
  environment.sessionVariables = {
    # Enable native Wayland support in Proton where supported.
    PROTON_ENABLE_WAYLAND = "1";

    # Enable Proton's WoW64 mode (64-bit and 32-bit Windows applications).
    PROTON_USE_WOW64 = "1";

    # MESA_VK_WSI_PRESENT_MODE: latency.globalImmediatePresent in latency.nix
  };
}
