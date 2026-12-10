{ config, lib, pkgs, helpers, ... }:

# Input-latency switches, one per change, so each can be measured on its own
# and turned off again (docs/latency.md). Everything here applies by itself:
# nothing is set per game. The experiments start off.

let
  cfg = config.latency;

  # Set the SCHED_FIFO priority (first argument) of the USB host controllers'
  # interrupt threads. Runs as a systemd unit, not from udev directly:
  # systemd-udevd's sandbox (RestrictRealtime=yes) refuses SCHED_FIFO to its
  # RUN programs. Shell builtins only, apart from one chrt per thread.
  #
  # Threads are "irq/N-xhci_hcd" with MSI/MSI-X, "irq/N-xhci_hcd:usbM" with a
  # legacy interrupt (which other devices may share, hence matching on the
  # name, not N). A thread that exits mid-scan is skipped; any other failure
  # is logged, but the unit stays active so that stopping it still puts the
  # threads it did set back at 50.
  xhciIrqPriority = pkgs.writeShellScript "xhci-irq-priority" ''
    prio=$1
    found=0
    for c in /proc/[0-9]*/comm; do
      { IFS= read -r name < "$c"; } 2>/dev/null || continue
      [[ $name =~ ^irq/[0-9]+-xhci ]] || continue
      found=1
      pid=''${c#/proc/}
      pid=''${pid%/comm}
      if ${pkgs.util-linux}/bin/chrt -f -p "$prio" "$pid"; then
        echo "$name ($pid): SCHED_FIFO $prio"
      elif [ -e "/proc/$pid" ]; then
        echo "$name ($pid): could not set SCHED_FIFO $prio" >&2
      fi
    done
    if ((!found)) && compgen -G "/sys/bus/pci/drivers/xhci_hcd/0000:*" >/dev/null; then
      echo "xHCI controllers are bound, but no xHCI interrupt threads were found (is threadirqs on?)" >&2
    fi
    exit 0
  '';

  minTtlPath = "/sys/kernel/mm/lru_gen/min_ttl_ms";

  # One rule per vendor; products are matched as alternatives (a|b), and an
  # empty list matches every product of the vendor.
  usbPowerOn = vendor: products: lib.concatStrings [
    ''ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="${vendor}", ''
    (lib.optionalString (products != [ ])
      ''ATTR{idProduct}=="${lib.concatStringsSep "|" products}", '')
    ''TEST=="power/control", ATTR{power/control}="on"''
  ];

  inherit (helpers.peripherals) logitechProX2 wooting;
in
{
  options.latency = {
    globalImmediatePresent = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Force every Vulkan app to IMMEDIATE presentation
        (MESA_VK_WSI_PRESENT_MODE=immediate). Only the active fullscreen
        window can tear under KWin, so windowed apps gain nothing and lose
        FIFO throttling (they render uncapped) and in-game V-Sync toggles stop
        working. DXVK and VKD3D-Proton already pick IMMEDIATE when V-Sync is
        off in the game, so with this off games still tear when asked to.
      '';
    };

    protonLowLatency = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Run every Proton-CachyOS game's Direct3D 9-11 through the
          dxvk-low-latency fork Proton-CachyOS ships (PROTON_DXVK_LOWLATENCY=1).
          Its default pacing keeps the GPU's queue of finished-but-not-shown
          frames short when the game is GPU-bound, which is where upstream
          DXVK's queue of up to 3 frames adds latency; the fork's README notes
          the pacing can cost a few fps. No per-game setup: Steam and Faugus
          inherit it from the session. The fork is a release of its own
          (based on DXVK 3.1.1) rather than the development DXVK Proton-CachyOS
          otherwise uses. Anti-cheat: async shaders stay off in this mode, and
          a Proton-CachyOS changelog says that "should make it safe" for
          anti-cheat games, but the fork's author says to use it at your own
          risk. Direct3D 12 and native Vulkan games are not affected.
        '';
      };

      vrr = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Use the fork's VRR pacing (DXVK_FRAME_PACE=low-latency-vrr): it
          also caps the frame rate 5% below the refresh rate, so frames never
          wait for V-Sync. Only for a monitor with Adaptive Sync on in KWin
          (System Settings > Display; "Automatic" is enough): on a fixed
          refresh rate the cap makes motion uneven.
        '';
      };
    };

    threadIrqs = lib.mkOption {
      type = lib.types.bool;
      default = cfg.xhciIrqPriority.enable;
      defaultText = lib.literalExpression "config.latency.xhciIrqPriority.enable";
      description = ''
        Run interrupt handlers as kernel threads (the threadirqs kernel
        parameter). Every interrupt then costs a thread wake-up and two
        context switches; what it buys is that the threads' priorities can be
        set (xhciIrqPriority), so it is on only when that is. Takes effect at
        the next boot.
      '';
    };

    xhciIrqPriority = {
      enable = lib.mkEnableOption ''
        a higher real-time priority for the USB (xHCI) interrupt threads, so
        mouse and keyboard interrupts run before the other interrupt threads
        (all SCHED_FIFO 50 with threadirqs). Needs threadIrqs, which follows
        this option, so turning it on takes effect after the next reboot (the
        threads only exist with threadirqs); turning it off puts the threads
        back at 50 on switch and drops threadirqs at the next boot.
        Expected effect: microseconds, and only under heavy interrupt load'';

      priority = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 80;
        description = ''
          SCHED_FIFO priority of the xHCI interrupt threads. Above 50, the
          default of every other interrupt thread. Check with
          `ps -eLo rtprio,comm | sort -n` that nothing audio-critical runs
          between 50 and this value.
        '';
      };
    };

    mglruMinTtl = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Protect the working set from eviction under memory pressure with
          MGLRU's min_ttl_ms (kernel docs: "prevent the working set of N
          milliseconds from getting evicted"). When a game plus the desktop
          outgrow RAM and zram (swappiness 150 already sends cold pages to
          zram first), the OOM killer ends a process instead of the whole
          desktop stalling while recently used pages are evicted and read
          back. The process killed is usually the largest, which can be the
          game itself.
        '';
      };

      ms = lib.mkOption {
        type = lib.types.ints.positive;
        default = 1000;
        description = "Working-set protection window in milliseconds.";
      };
    };

    gamePmQos = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          While GameBoost's game mode is on (desktops, and laptops on AC),
          hold a CPU wake-up latency limit through PM QoS
          (/dev/cpu_dma_latency), so idle cores stay out of the deep C-states
          whose exit takes tens to hundreds of microseconds. Released the
          moment the game ends or the helper dies. Costs idle power during
          play (cores idle in C1 instead of CC6), which can also take a
          little from the boost headroom of busy cores.
        '';
      };

      maxLatencyUs = lib.mkOption {
        type = lib.types.ints.between 0 1000000;
        default = 2;
        description = ''
          Highest C-state exit latency allowed during a game, in
          microseconds. 2 keeps C1 (exit ~1 us) and blocks the deeper states;
          0 allows only polling and burns power on every idle core.
        '';
      };
    };

    scx = {
      enable = lib.mkEnableOption ''
        a sched_ext CPU scheduler (through scx_loader) in place of the
        kernel's EEVDF. GameBoost's render-thread slice is skipped then, and
        its cgroup cpu.weight boost only applies if the chosen scheduler
        honours cgroup weights. Switch at runtime with `scxctl`'';

      scheduler = lib.mkOption {
        type = lib.types.str;
        default = "scx_lavd";
        description = "Scheduler scx_loader starts at boot.";
      };

      mode = lib.mkOption {
        type = lib.types.enum [ "Auto" "Gaming" "PowerSave" "LowLatency" "Server" ];
        default = "Gaming";
        description = ''
          scx_loader mode; picks the scheduler's flags (scx_lavd Gaming:
          --performance --pinned-slice-us 500).
        '';
      };
    };

    inputUsbPowerOn = lib.mkEnableOption ''
      keeping USB power management off for the mouse receiver, the wired
      mouse and Wooting keyboards, so they can never be autosuspended. Only
      matters if something turns autosuspend on for them; check with
      `cat /sys/bus/usb/devices/*/power/control`. Applies when a device is
      plugged in, so replug or reboot after switching; turning it off does
      not reset devices already set'';

    pipewireLowLatency = lib.mkEnableOption ''
      a smaller PipeWire graph quantum (256 frames, apps may go down to 64 at
      48 kHz), which lowers audio latency for voice chat and games that ask
      for it. Lower quanta cost more CPU wake-ups and risk crackling'';
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.globalImmediatePresent {
      environment.sessionVariables.MESA_VK_WSI_PRESENT_MODE = "immediate";
    })

    # Proton only runs for gaming users.
    (lib.mkIf (cfg.protonLowLatency.enable && config.dotfiles.features.gaming.enable) {
      environment.sessionVariables = {
        PROTON_DXVK_LOWLATENCY = "1";
      } // lib.optionalAttrs cfg.protonLowLatency.vrr {
        DXVK_FRAME_PACE = "low-latency-vrr";
      };
    })

    (lib.mkIf cfg.threadIrqs {
      boot.kernelParams = [ "threadirqs" ];
    })

    (lib.mkIf cfg.xhciIrqPriority.enable {
      assertions = [{
        assertion = cfg.threadIrqs;
        message = "latency.xhciIrqPriority needs latency.threadIrqs: without threadirqs there are no interrupt threads to raise.";
      }];

      # Started at boot; restarted when a controller is bound later
      # (hotplug), since a running oneshot ignores another start. Stopping it
      # (option turned off, rollback) puts the threads back at 50.
      systemd.services.xhci-irq-priority = {
        description = "Raise USB (xHCI) interrupt thread priority";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${xhciIrqPriority} ${toString cfg.xhciIrqPriority.priority}";
          ExecStop = "${xhciIrqPriority} 50";
        };
      };

      services.udev.extraRules = ''
        ACTION=="bind", SUBSYSTEM=="pci", DRIVER=="xhci_hcd", RUN+="${config.systemd.package}/bin/systemctl --no-block try-restart xhci-irq-priority.service"
      '';
    })

    # A unit rather than a tmpfiles line so that turning the option off, or
    # rolling back, writes the kernel default (0) again without a reboot.
    (lib.mkIf cfg.mglruMinTtl.enable {
      systemd.services.mglru-min-ttl = {
        description = "MGLRU working-set protection";
        wantedBy = [ "multi-user.target" ];
        unitConfig.ConditionPathExists = minTtlPath;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.runtimeShell} -c 'echo ${toString cfg.mglruMinTtl.ms} > ${minTtlPath}'";
          ExecStop = "${pkgs.runtimeShell} -c 'echo 0 > ${minTtlPath}'";
        };
      };
    })

    (lib.mkIf cfg.scx.enable {
      services.scx-loader = {
        enable = true;
        config = {
          default_sched = cfg.scx.scheduler;
          default_mode = cfg.scx.mode;
        };
      };
    })

    (lib.mkIf cfg.inputUsbPowerOn {
      # The wireless mouse is no USB device of its own; its receiver is.
      services.udev.extraRules = lib.concatLines [
        "# Logitech receiver and wired PRO X 2, Wooting keyboards: no autosuspend"
        (usbPowerOn logitechProX2.receiver.vendor
          (map (d: d.product) [ logitechProX2.receiver logitechProX2.wired ]))
        (usbPowerOn wooting.vendor [ ])
        (usbPowerOn (lib.head wooting.legacy).vendor (map (k: k.product) wooting.legacy))
      ];
    })

    (lib.mkIf cfg.pipewireLowLatency {
      services.pipewire.extraConfig = {
        pipewire."92-low-latency"."context.properties" = {
          "default.clock.rate" = 48000;
          "default.clock.quantum" = 256;
          "default.clock.min-quantum" = 64;
        };

        pipewire-pulse."92-low-latency"."pulse.properties" = {
          "pulse.min.req" = "64/48000";
          "pulse.min.quantum" = "64/48000";
          "pulse.default.req" = "256/48000";
        };
      };
    })
  ];
}
