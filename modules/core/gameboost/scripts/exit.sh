#!/bin/bash

# Original values saved by start.sh.
STATE=/run/gameboost/state
# CUPS units start.sh stopped for the game.
CUPS_STOPPED=/run/gameboost/cups
# start.sh froze background.slice.
FROZEN=/run/gameboost/frozen
# The user and the desktop parts start.sh unloaded.
DESKTOP=/run/gameboost/desktop

# as_user, shared by the hook scripts.
# shellcheck source=session.sh
. "${BASH_SOURCE[0]%/*}/session.sh"

HAVE_STATE=0
SAVED_FILES=()
SAVED_VALUES=()

load_state() {
    local f v
    [ -f "$STATE" ] || return 0
    HAVE_STATE=1
    while IFS='=' read -r f v || [ -n "$f" ]; do
        SAVED_FILES+=("$f")
        SAVED_VALUES+=("$v")
    done < "$STATE"
}

# restore_saved PATTERN: restore entries whose path matches the glob
# PATTERN, newest first (GPU profile before level). Returns 1 without a state
# file. A glob, not a regex: bash compiles a =~ regex again on every test,
# which made this loop most of exit.sh's CPU time.
restore_saved() {
    ((HAVE_STATE)) || return 1
    local i
    for ((i = ${#SAVED_FILES[@]} - 1; i >= 0; i--)); do
        # shellcheck disable=SC2053 # $1 is a pattern
        [[ ${SAVED_FILES[i]} == $1 ]] &&
            echo "${SAVED_VALUES[i]}" > "${SAVED_FILES[i]}" 2>/dev/null
    done
    return 0
}

is_laptop() {
    [ -d /sys/class/power_supply/BAT0 ] || [ -d /sys/class/power_supply/BAT1 ]
}

set_cpu_governor() {
    local cpu governor available epp

    systemctl stop --no-block gameboost-hold.service 2>/dev/null
    [[ ${GAMEBOOST_PMQOS-} == 1 ]] &&
        systemctl stop --no-block gameboost-pmqos.service 2>/dev/null

    restore_saved '@(*cpufreq*|*intel_pstate*|*amd_x3d_mode*|*cpu.weight*|*cpu.idle*)' && return

    # power-profiles-daemon owns the governor and EPP: don't fight it.
    systemctl is-active --quiet power-profiles-daemon.service && return

    # Fallback without state file.
    read -r available 2>/dev/null < /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors
    available=" $available "

    if [[ $available == *" powersave "* ]]; then
        governor=powersave
    elif [[ $available == *" ondemand "* ]]; then
        governor=ondemand
    elif [[ $available == *" conservative "* ]]; then
        governor=conservative
    else
        return 1
    fi

    if is_laptop; then
        epp=balance_power
    else
        epp=balance_performance
    fi

    # Keep boost enabled
    if [ -f /sys/devices/system/cpu/cpufreq/boost ]; then
        echo 1 > /sys/devices/system/cpu/cpufreq/boost
    fi

    for cpu in /sys/devices/system/cpu/cpu*/cpufreq; do
        [ -f "$cpu/scaling_governor" ] &&
            echo "$governor" > "$cpu/scaling_governor" 2>/dev/null

        [ -f "$cpu/energy_performance_preference" ] &&
            echo "$epp" > "$cpu/energy_performance_preference" 2>/dev/null
    done
}

# Restore automatic power management on all GPUs (VGA, 3D, display controllers)
set_gpu_auto() {
    local gpu class

    restore_saved '@(*pp_power_profile_mode*|*power_dpm_force_performance_level*|/sys/bus/pci/devices/*/power/control)' && return

    # Fallback without state file: profile before level (needs "manual").
    for gpu in /sys/bus/pci/devices/*; do
        read -r class 2>/dev/null < "$gpu/class" || continue
        case $class in 0x0300* | 0x0302* | 0x0380*) ;; *) continue ;; esac

        # AMD
        [ -f "$gpu/pp_power_profile_mode" ] && echo 0 > "$gpu/pp_power_profile_mode" 2>/dev/null
        [ -f "$gpu/power_dpm_force_performance_level" ] && echo auto > "$gpu/power_dpm_force_performance_level"
        [ -f "$gpu/power/control" ] && echo auto > "$gpu/power/control"
    done
}

# The three process names are read from /proc/PID/comm with builtins
# (pgrep opens five files per process for the same answer); the .exe count
# only runs while winedevice.exe does.
kill_lingering_processes() {
    local comm name wl=0 reaper=0 winedevice=0

    for comm in /proc/[0-9]*/comm; do
        IFS= read -r name < "$comm" || continue
        case $name in
            gamescope-wl) wl=1 ;;
            gamescopereaper) reaper=1 ;;
            winedevice?exe) winedevice=1 ;;
        esac
    done 2>/dev/null

    ((!wl && reaper)) && killall -9 gamescopereaper 2>/dev/null

    ((winedevice)) && [ "$(pgrep -fc '\.exe$')" -eq 1 ] &&
        killall -9 winedevice.exe 2>/dev/null
}

restore_sata_power_management() {
    local host

    restore_saved '*link_power_management_policy*' && return

    for host in /sys/class/scsi_host/host*/link_power_management_policy; do
        echo med_power_with_dipm > "$host" 2>/dev/null
    done
}

restore_nvme_power_management() {
    local f def

    # /sys/block/nvme*: entries saved by an older start.sh.
    restore_saved '@(/sys/class/nvme/*|/sys/block/nvme*)' && return

    # Fallback without state file: the boot-time tolerance, which turns APST
    # back on.
    read -r def 2>/dev/null < /sys/module/nvme_core/parameters/default_ps_max_latency_us || return 0
    [[ $def == +([0-9]) ]] || return 0
    # Capped as the kernel does at boot (the file takes an s32).
    ((${#def} > 10 || def > 2147483647)) && def=2147483647
    for f in /sys/class/nvme/nvme*/power/pm_qos_latency_tolerance_us; do
        echo "$def" > "$f" 2>/dev/null
    done
}

restore_pcie_power_management() {
    local pci

    restore_saved '@(/sys/bus/pci/devices/*/power/control|*pcie_aspm*)' && return

    for pci in /sys/bus/pci/devices/*/power/control; do
        echo auto > "$pci" 2>/dev/null
    done
    echo default > /sys/module/pcie_aspm/parameters/policy 2>/dev/null
}

# Start the CUPS units start.sh stopped (socket first, then the service if
# cupsd was running).
start_cups() {
    local units=()
    [ -f "$CUPS_STOPPED" ] || return 0
    mapfile -t units < "$CUPS_STOPPED"
    rm -f "$CUPS_STOPPED"
    ((${#units[@]})) && systemctl start --no-block "${units[@]}" 2>/dev/null
}

# Thaw the maintenance start.sh froze, before a deferred upgrade starts into
# the slice.
thaw_maintenance() {
    [ -f "$FROZEN" ] || return 0
    rm -f "$FROZEN"
    systemctl thaw background.slice 2>/dev/null
}

# Undo exactly what start.sh's trim_desktop recorded: load again the KWin
# effects and kded modules it unloaded (only under Plasma: elsewhere there is
# no KWin to answer, and each call would wait out its timeout), and put
# cosmic-comp back at its previous nice value, every thread. If the session is
# gone, the calls fail, which is harmless: the next login loads everything
# anyway. A PID that is no longer cosmic-comp (the compositor restarted) is
# skipped: the new one started at its normal priority.
restore_desktop() {
    local uid gid kind name value plasma=0 t tids
    [[ ${GAMEBOOST_DESKTOP-} == plasma ]] && plasma=1
    # Waits for a trim_desktop that is still running (see start.sh).
    exec 8> "$DESKTOP.lock"
    flock 8
    [ -f "$DESKTOP" ] || return 0
    {
        read -r uid gid
        while read -r kind name value; do
            case $kind in
                effect) ((plasma)) && as_user "$uid" "$gid" busctl --user --timeout=2 call org.kde.KWin /Effects org.kde.kwin.Effects loadEffect s "$name" ;;
                kded) ((plasma)) && as_user "$uid" "$gid" busctl --user --timeout=2 call org.kde.kded6 /kded org.kde.kded6 loadModule s "$name" ;;
                nice)
                    # The wrapped binary's comm (see is_cosmic_comp in start.sh).
                    IFS= read -r t < "/proc/$name/comm" || continue
                    case $t in cosmic-comp | .cosmic-comp-wr) ;; *) continue ;; esac
                    tids=()
                    for t in /proc/"$name"/task/*; do tids+=("${t##*/}"); done
                    renice -n "$value" -p "${tids[@]}" ;;
            esac >/dev/null 2>&1
        done
    } < "$DESKTOP"
    rm -f "$DESKTOP"
}

# An auto-upgrade that came due while the game ran (auto-update/main.sh
# skipped it and left this marker) starts now. gameboostd removes
# running.flag before running this script, so the upgrade gate lets it through.
# Only when the game ended: not when GameBoost itself is stopping or
# restarting (or crashed) while the game may still run; the marker then
# waits for the next game exit.
resume_deferred_upgrade() {
    [ -e /run/nixos-upgrade.deferred ] || return 0
    systemctl is-active --quiet gameboost.service || return 0
    rm -f /run/nixos-upgrade.deferred
    systemctl start --no-block nixos-upgrade.service 2>/dev/null
}

main() {
    load_state

    if ! is_laptop; then
        restore_sata_power_management
        restore_nvme_power_management
        restore_pcie_power_management
    fi

    set_cpu_governor
    set_gpu_auto
    kill_lingering_processes

    rm -f "$STATE"

    thaw_maintenance
    start_cups
    resume_deferred_upgrade
    # Last, so a slow session bus delays nothing else.
    restore_desktop
}

main "$@"
