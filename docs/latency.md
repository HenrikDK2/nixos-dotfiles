# Input latency

What this config does about input latency (mouse/keyboard → kernel → KWin → game → screen). Everything applies by itself, the same way GameBoost does: nothing is set per game and there are no launch options to type. None of it has been measured on this machine yet. Each change is a switch, so it can be turned off again if it doesn't help.

Versions this was checked against (flake.lock of 2026-11): kernel 7.3.4 (CachyOS, EEVDF, HZ=1000, full preemption), KWin/Plasma 6.8.3, Mesa 26.3.0, libinput 1.31.3, PipeWire 1.6.11, scx 1.1.4.

## What runs automatically

| When | What | Why |
|---|---|---|
| Every game (GameBoost) | Holds a 2 µs CPU wake-up latency limit (`/dev/cpu_dma_latency`) for as long as game mode is on (desktops, laptops on AC). The kernel drops it the moment the game ends or the helper dies. | Idle cores stay in C1 instead of deep C-states that take tens to hundreds of µs to wake, which delays the game's threads, interrupts and timers. Costs idle power during play. |
| Every Proton game, D3D9–11 | `PROTON_DXVK_LOWLATENCY=1` in the session: Proton-CachyOS uses its dxvk-low-latency build (a DXVK 3.1.1-based release instead of the development DXVK it otherwise ships). | Upstream DXVK lets up to 3 finished frames queue when the GPU is the bottleneck; the fork's pacing keeps that queue short, at the cost of a few fps. Async shaders stay off in this mode; a Proton-CachyOS changelog says that "should make it safe" for anti-cheat games, while the fork's author says to use it at your own risk. |
| Always | MGLRU working-set protection (`min_ttl_ms = 1000`). | When RAM and zram run out, a process is OOM-killed instead of the desktop stalling. That is usually the largest process, which can be the game. |
| Always | Mouse middle-button emulation pinned off. | With it on, libinput can hold back each left or right click for up to 50 ms, waiting for a chord. |

Already in place before these changes: GameBoost's priority, I/O, cgroup, GPU power-profile, PCIe/NVMe/SATA and render-thread boosts; `DelayFocusInterval = 0`; `PROTON_ENABLE_WAYLAND=1` (measured ~3 ms lower latency than XWayland); the immediate (tearing) Vulkan present mode. Games that integrate AMD Anti-Lag 2 can use it through RADV (Mesa 26.3+) once it is turned on in the game's menu; other games get nothing from that.

## Switches

All in `modules/performance/latency.nix`, set from any system module:

```nix
latency.protonLowLatency.vrr = true;
```

| Option | Default | Effect |
|---|---|---|
| `gamePmQos.enable` / `.maxLatencyUs` | on / 2 | The GameBoost wake-up latency hold above. 0 µs = poll only (hot). |
| `protonLowLatency.enable` | on | The Proton low-latency DXVK above. |
| `protonLowLatency.vrr` | off | **Turn on if the monitor has Adaptive Sync** (and it is on in System Settings → Display; "Automatic" is enough). The fork then paces to the display's refresh cycle and caps 5% below the refresh rate, so frames never wait for V-Sync: the lowest-latency smooth setup. On a fixed refresh rate the cap makes motion uneven, so it is off by default. |
| `mglruMinTtl.enable` / `.ms` | on / 1000 | Working-set protection above. |
| `globalImmediatePresent` | on (unchanged) | `MESA_VK_WSI_PRESENT_MODE=immediate` for every Vulkan app. Only the active fullscreen window can tear in KWin, so windowed apps gain nothing; they lose V-Sync throttling (uncapped rendering, heat) and in-game V-Sync toggles stop working. Games already use immediate mode when V-Sync is off in their own settings, so turning this off keeps tearing in games. |
| `threadIrqs` | follows `xhciIrqPriority` (off) | `threadirqs` kernel parameter. On its own it only adds a thread wake-up and two context switches per interrupt (8,000/s with an 8 kHz mouse); its one use is making `xhciIrqPriority` possible, so it is on exactly when that is. |
| `xhciIrqPriority.enable` / `.priority` | off / 80 | USB controller interrupt threads at SCHED_FIFO 80, above the other interrupt threads (50), set by `xhci-irq-priority.service` (check with `ps -eLo rtprio,comm \| grep xhci`). Turning it on also turns on `threadIrqs`, so it takes effect after the next reboot; turning it off puts them back at 50 at once and drops threadirqs at the next boot. Microseconds at most; no published measurement. |
| `scx.enable` / `.scheduler` / `.mode` | off / `scx_lavd` / `Gaming` | sched_ext CPU scheduler via scx_loader. Unknown benefit on a desktop. GameBoost's render-thread slice is skipped under it, and its cgroup weight boost depends on the scheduler. |
| `inputUsbPowerOn` | off | Never autosuspend the mouse receiver, wired mouse and Wooting keyboards. Only matters if something turned autosuspend on (`cat /sys/bus/usb/devices/*/power/control`). Applies when a device is plugged in: replug or reboot after switching. |
| `pipewireLowLatency` | off | PipeWire quantum 256 (apps may go to 64) at 48 kHz: lower audio latency, more risk of crackling. |

Not changed, on purpose:

- **CPU governor and power-profiles-daemon.** On amd-pstate (active), power-profiles-daemon writes both the governor and EPP from its profile, and powerdevil selects "performance" on AC at login. So the `performance` governor that `cpu-governor.service` sets at boot on the desktop is redundant rather than conflicting.
- **Polling rate.** It is a device setting. Above about 2 kHz the gain is at most ~0.4 ms, and some games stutter at 8 kHz. `usbhid.mousepoll` does nothing on xHCI.

## Checking that it works

```bash
gameboost-status
```

During a game this shows "cpu idle: deep C-states blocked". To read the active limit in µs:

```bash
sudo od -An -td4 /dev/cpu_dma_latency
```

It prints 2000000000 when no limit is held.

To compare a switch on and off, keep the game, scene and settings the same, run each setting a few times alternating (A-B-B-A), and keep the change only if the difference is bigger than the spread between runs of the same setting. Useful tools:

| Measures | Tool |
|---|---|
| Scheduling jitter | `cyclictest` (`nix shell nixpkgs#rt-tests`) |
| Run-queue latency | `runqlat` (`nixpkgs#bcc`) |
| Frametimes | `nixpkgs#mangohud` logs |
| Polling rate | `evhz` |
| Input to screen | [click2photon](https://github.com/marconett/click2photon) or a slow-motion camera |

To undo a change: `sudo nixos-rebuild switch --rollback`, or pick an older generation in the boot menu. `threadIrqs` (and with it, turning `xhciIrqPriority` on) and `inputUsbPowerOn` only change at the next boot (or replug); the rest apply and undo on switch.

## Considered and left out

| Idea | Why not |
|---|---|
| Tearing rule for all windows, global `maxFrameLatency`/`VKD3D_SWAPCHAIN_LATENCY_FRAMES`, global `low_latency_layer` | Tried here and removed. Cursor drawn at the game's frame rate while tearing (bugs.kde.org 512591), GPU starvation and clock drops, and open crash and GPU-hang bugs. RADV now covers Anti-Lag 2 games natively, but not the layer's Reflex support. |
| `PROTON_VKD3D_LOWLATENCY` for D3D12 | The fork documents status limitations. D3D12 games that integrate Anti-Lag 2 get it from RADV; others get nothing from this config. |
| `usbhid.*poll`, xHCI interrupt moderation | No effect on xHCI / fixed at 40 µs, below the 125 µs report interval. |
| `KWIN_DRM_NO_AMS`, `KWIN_FORCE_SW_CURSOR`, `KWIN_DRM_DISABLE_TRIPLE_BUFFERING`, `KWIN_DRM_OVERRIDE_SAFETY_MARGIN`, `KWIN_DRM_DELAY_VRR_CURSOR_UPDATES` | Lose atomic modesetting features, are workarounds that risk stutter, or no longer exist. Triple buffering is already off under VRR and tearing. |
| `nohz_full`/`isolcpus`, `services.irqbalance` | Wine threads move between cores; irqbalance moves IRQs mid-session. |
| `idle=poll`, `processor.max_cstate=1` | Permanent power cost. The GameBoost hold does the same only during games. |
| BORE kernel, PREEMPT_LAZY | Gains are anecdotal; lazy preemption is aimed at throughput. |
| `transparent_hugepage=madvise`, amdgpu parameters, `RADV_PERFTEST` | No latency evidence; THP defrag is already `madvise`. |
| Frame generation (lsfg-vk), gamescope | They add latency, so they are not turned on for everything. |
