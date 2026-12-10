#!/bin/bash

# Original values, restored by exit.sh.
STATE=/run/gameboost/state
# Marks background.slice as frozen by GameBoost, for exit.sh.
FROZEN=/run/gameboost/frozen
# The user and the desktop parts unloaded for the game, for exit.sh.
DESKTOP=/run/gameboost/desktop
# The render thread picked for this game session: "TID STARTTIME OLDSLACK".
RENDER=/run/gameboost/render
# Unit properties changed at runtime, for exit.sh (see set_unit_prop).
UNITS=/run/gameboost/units
# The game's transient scope: "UID GID UNIT" (see game_scope).
SCOPE=/run/gameboost/scope
# System counters at the start of game mode, for exit.sh's session line.
SESSION=/run/gameboost/session
FLAG=/run/gameboost/running.flag

# as_user, shared by the hook scripts.
# shellcheck source=session.sh
. "${BASH_SOURCE[0]%/*}/session.sh"
# pp_profile: amdgpu's power profile table; read_value.
# shellcheck source=gpu.sh
. "${BASH_SOURCE[0]%/*}/gpu.sh"

# $STATE records, one per line: "FILE<TAB>ORIGINAL<TAB>APPLIED". exit.sh
# takes ORIGINAL from a file's first record and APPLIED from its last, and
# restores a file only if it still holds APPLIED (see restore_state there).
# "-" for ORIGINAL: it couldn't be read; for APPLIED: the write didn't take.
#
# SAVED: files with a record, APPLIED: their last applied value. Seeded from
# an existing $STATE (an interrupted run, or an earlier run of this game
# mode), so an original is never recorded twice and the first one counts.
declare -A SAVED=() APPLIED=()
N_APPLIED=0 N_FAILED=0

load_saved() {
    local line f
    [ -f "$STATE" ] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line == *$'\t'*$'\t'* ]]; then
            f=${line%%$'\t'*}
            APPLIED[$f]=${line##*$'\t'}
        else
            f=${line%=*}   # "FILE=VALUE" from an older start.sh
        fi
        [ -n "$f" ] && SAVED[$f]=1   # empty subscript would abort main
    done < "$STATE"
    load_units
}

# is_saved FILE: true if FILE has a record. If $STATE was removed meanwhile
# (exit.sh of a previous game), nothing counts as saved any more.
is_saved() {
    [ -f "$STATE" ] || SAVED=() APPLIED=()
    [[ -n ${SAVED[$1]+x} ]]
}

# record FILE ORIGINAL APPLIED: append a record (one write: lines from
# start.sh runs side by side never mix).
record() {
    printf '%s\t%s\t%s\n' "$1" "${2:--}" "$3" >> "$STATE"
    SAVED[$1]=1
    APPLIED[$1]=$3
}

# save_original FILE APPLIED: record FILE's current value as its original
# (first record only) before it is changed to APPLIED.
save_original() {
    local orig=-
    if ! is_saved "$1"; then
        read_value "$1" && orig=$REPLY
        record "$1" "$orig" "$2"
    elif [[ ${APPLIED[$1]-} != "$2" ]]; then
        record "$1" - "$2"
    fi
}

# write_failed FILE VALUE: the write didn't take; exit.sh leaves FILE alone.
write_failed() {
    record "$1" - -
    N_FAILED=$((N_FAILED + 1))
    echo "<4>gameboost: write $1=$2 failed" >&2
}

# set_saved FILE VALUE: record FILE's original, write VALUE and read it back.
# Returns 1 if FILE isn't writable or the write didn't take.
set_saved() {
    [ -w "$1" ] || return 1
    save_original "$1" "$2"
    echo "$2" 2>/dev/null > "$1"
    if read_value "$1" && [[ $REPLY == "$2" ]]; then
        N_APPLIED=$((N_APPLIED + 1))
        return 0
    fi
    write_failed "$1" "$2"
    return 1
}

# $UNITS records, one per line: "MANAGER<TAB>UNIT<TAB>PROP<TAB>ORIGINAL",
# MANAGER "system" or the user manager's "UID:GID" (unit_ctl). Each is
# written before the change; exit.sh puts ORIGINAL back from the first record
# of each property (empty: the property's default). Runtime properties
# (/run/systemd/*.control) survive a daemon-reload, unlike a raw cgroupfs
# write, and go away at reboot.
declare -A UNIT_SAVED=()

# set_unit_prop MANAGER UNIT PROP VALUE: record PROP's current value (once)
# and set VALUE at runtime. False if UNIT isn't loaded or the change failed.
set_unit_prop() {
    local m=$1 unit=$2 prop=$3 key=$1/$2/$3 line load='' orig=''
    [ -f "$UNITS" ] || UNIT_SAVED=()   # exit.sh of a previous game removed it
    if [[ -z ${UNIT_SAVED[$key]+x} ]]; then
        while IFS= read -r line; do
            case $line in
                LoadState=*) load=${line#*=} ;;
                "$prop"=*) orig=${line#*=} ;;
            esac
        done < <(unit_ctl "$m" show -p LoadState -p "$prop" "$unit" 2>/dev/null)
        [[ $load == loaded ]] || return 1
        [[ $orig == '[not set]' ]] && orig=''
        printf '%s\t%s\t%s\t%s\n' "$m" "$unit" "$prop" "$orig" >> "$UNITS"
        UNIT_SAVED[$key]=1
    fi
    unit_ctl "$m" set-property --runtime "$unit" "$prop=$4" 2>/dev/null
}

# load_units: UNIT_SAVED from an existing $UNITS (as load_saved).
load_units() {
    local m unit prop
    [ -f "$UNITS" ] || return 0
    while IFS=$'\t' read -r m unit prop _; do
        [[ -n $prop ]] && UNIT_SAVED[$m/$unit/$prop]=1
    done < "$UNITS"
}

# Unit states from fetch_active, each for one unit_active check.
declare -A ACTIVE=()

# fetch_active UNIT...: the states of UNIT... in one systemctl call, for the
# unit_active checks apply_system makes right after: one exec instead of one
# per unit. A state that didn't come back is asked again on its own then.
# Only for checks with no blocking work in between, so that each state is as
# current as a live query would be.
fetch_active() {
    local out u
    { out=$(systemctl is-active "$@"); } 2>/dev/null
    for u; do
        [[ -n ${out%%$'\n'*} ]] && ACTIVE[$u]=${out%%$'\n'*}
        if [[ $out == *$'\n'* ]]; then out=${out#*$'\n'}; else out=''; fi
    done
}

# unit_active UNIT: as systemctl is-active --quiet UNIT (active, reloading
# or refreshing), from a state fetch_active left for it, which is used once
# so that a later check asks systemd again.
unit_active() {
    local state=${ACTIVE[$1]-}
    if [[ -n $state ]]; then
        unset 'ACTIVE[$1]'
        [[ $state == active || $state == reloading || $state == refreshing ]]
        return
    fi
    systemctl is-active --quiet "$1"
}

# ppd_drives_cpu: power-profiles-daemon is running and drives the CPU itself
# (amd-pstate in active mode, or intel_pstate). Its "performance" profile then
# sets the governor, EPP and boost, so GameBoost holds that profile instead of
# writing the same files behind PPD's back.
ppd_drives_cpu() {
    local driver status
    systemctl is-active --quiet power-profiles-daemon.service || return 1
    # stderr is redirected outside $(): bash runs a $() holding one command
    # without redirections by exec, with no second fork.
    { driver=$(busctl --system get-property org.freedesktop.UPower.PowerProfiles \
        /org/freedesktop/UPower/PowerProfiles org.freedesktop.UPower.PowerProfiles \
        CpuDriver); } 2>/dev/null || return 1
    case $driver in
        's "intel_pstate"') return 0 ;;
        's "amd_pstate"')
            # PPD only drives amd-pstate in active (EPP) mode.
            read -r status 2>/dev/null < /sys/devices/system/cpu/amd_pstate/status
            [[ $status == active ]] ;;
        *) return 1 ;;
    esac
}

set_cpu_performance() {
    local cpu f

    # The hold is released by exit.sh, or by PPD itself if the helper dies.
    # A refused hold (or no PPD) falls back to writing sysfs directly.
    local direct=1
    if ppd_drives_cpu; then
        if systemctl start gameboost-hold.service 2>/dev/null; then
            direct=0
        else
            echo "<4>gameboost: power-profiles-daemon did not grant the performance hold; setting the CPU directly" >&2
        fi
    fi
    if ((direct)); then
        # Boost: acpi-cpufreq (global), amd-pstate (per CPU), intel_pstate.
        for f in /sys/devices/system/cpu/cpufreq/boost /sys/devices/system/cpu/cpu*/cpufreq/boost; do
            set_saved "$f" 1
        done
        set_saved /sys/devices/system/cpu/intel_pstate/no_turbo 0

        for cpu in /sys/devices/system/cpu/cpu*/cpufreq; do
            # EPP first: amd-pstate rejects EPP writes under "performance".
            set_saved "$cpu/energy_performance_preference" performance
            set_saved "$cpu/scaling_governor" performance
        done
    fi

    # Dual-CCD X3D: prefer the V-Cache CCD (BIOS CPPC = "Driver"). PPD does
    # not touch this.
    for f in /sys/bus/platform/drivers/amd_x3d_vcache/*/amd_x3d_mode; do
        set_saved "$f" cache
    done
}

# Keep idle cores out of deep C-states for the game (gameboost-pmqos, see
# latency.gamePmQos). --no-block: nothing here depends on it, and the hold
# ends when the unit stops or the helper dies.
hold_wakeup_latency() {
    [[ ${GAMEBOOST_PMQOS-} == 1 ]] || return 0
    unit_active gameboost-pmqos.service 2>/dev/null && return 0
    # In the background: the helper's start can take up to its 5 s timeout.
    {
        systemctl start gameboost-pmqos.service 2>/dev/null ||
            echo "<4>gameboost: the CPU wake-up latency limit could not be set (gameboost-pmqos failed)" >&2
    } &
}

# try_write FILE VALUE: write VALUE to a sysfs file; fails if the kernel
# rejects it.
try_write() {
    echo "$2" > "$1" 2>/dev/null
}

# lact_switches_profiles: LACT (services.lact) is running and switches its
# own profiles by rule, which may include the GPU power profile: leave the
# profile to it rather than have both write it.
lact_switches_profiles() {
    local line
    unit_active lactd.service 2>/dev/null || return 1
    while IFS= read -r line; do
        [[ $line == auto_switch_profiles:*true* ]] && return 0
    done 2>/dev/null < /etc/lact/config.yaml
    return 1
}

# set_profile GPU: switch GPU's power profile to 3D_FULL_SCREEN and check it
# took. swsmu GPUs (Navi/RDNA dGPUs, Renoir, Van Gogh) accept a profile in
# "auto", which keeps the driver's own workload switching; "manual" would
# turn that off. powerplay GPUs (Polaris/Tonga/Fiji, Vega10/20, Raven/Picasso
# APUs) need "manual", so that is the fallback when "auto" doesn't take. The
# original is saved before any write, so an interrupted start.sh never leaves
# a profile that exit.sh cannot undo. When the active profile can't be read
# back, nothing is changed: a profile GameBoost can't verify, it can't
# restore either.
set_profile() {
    local prof=$1/pp_power_profile_mode level=$1/power_dpm_force_performance_level lvl=''

    pp_profile "$prof"
    [[ -n $pp_idx ]] || return 0
    if [[ -z $pp_cur ]]; then
        echo "<4>gameboost: $1: GPU profile left alone, active profile unclear (layout $pp_layout)" >&2
        return 0
    fi
    [[ $pp_cur == "$pp_idx" ]] && return 0

    save_original "$prof" "$pp_idx"
    try_write "$prof" "$pp_idx" && pp_profile "$prof" && [[ $pp_cur == "$pp_idx" ]] &&
        { N_APPLIED=$((N_APPLIED + 1)); return 0; }

    read_value "$level" && lvl=$REPLY
    if [[ $lvl == manual ]] || set_saved "$level" manual; then
        # Record the profile again after the level: exit.sh restores each
        # file at its newest record, newest first, so it puts the profile
        # back while the level is still manual.
        record "$prof" - "$pp_idx"
        try_write "$prof" "$pp_idx" && pp_profile "$prof" && [[ $pp_cur == "$pp_idx" ]] &&
            { N_APPLIED=$((N_APPLIED + 1)); return 0; }
        # Didn't take either way: don't keep the GPU in manual for nothing.
        [[ $lvl != manual && -n $lvl ]] && try_write "$level" "$lvl" && record "$level" - "$lvl"
    fi
    write_failed "$prof" "$pp_idx"
    echo "<4>gameboost: $1: GPU profile not applied (3D_FULL_SCREEN=$pp_idx, active ${pp_cur:-?}, layout $pp_layout)" >&2
}

# Force performance mode on all GPUs (VGA, 3D, display controllers)
set_gpu_performance() {
    local gpu class lact=0
    lact_switches_profiles && lact=1

    for gpu in /sys/bus/pci/devices/*; do
        read -r class 2>/dev/null < "$gpu/class" || continue
        case $class in 0x0300* | 0x0302* | 0x0380*) ;; *) continue ;; esac

        set_saved "$gpu/power/control" on

        # AMD only: other drivers have no such file.
        [ -w "$gpu/pp_power_profile_mode" ] && ((!lact)) && set_profile "$gpu"
    done
}

disable_sata_power_management() {
    local host
    for host in /sys/class/scsi_host/host*/link_power_management_policy; do
        set_saved "$host" max_performance
    done
}

# Turn off APST (the drive's own idle power states), so the game's first read
# after a pause doesn't wait for the drive to wake (its exit latency, up to
# tens of ms). The kernel builds the APST table from each controller's latency
# tolerance and turns APST off at 0. The file exists only on drives with APST.
disable_nvme_power_management() {
    local f
    for f in /sys/class/nvme/nvme*/power/pm_qos_latency_tolerance_us; do
        set_saved "$f" 0
    done
}

disable_pcie_power_management() {
    local pci
    for pci in /sys/bus/pci/devices/*/power/control; do
        set_saved "$pci" on
    done
    set_saved /sys/module/pcie_aspm/parameters/policy performance
}

# tree_pids ROOT...: ROOT and every live descendant, in TREE. A game is often
# forked well after detection by a process that is not itself a match (Steam's
# pv-adverb/srt-bwrap, Proton's python script), and nice is only inherited at
# fork, so boosting just the matched PIDs can miss the game entirely.
# ppid map from /proc/PID/stat; comm may contain spaces, ')' or newlines, so
# the whole file is read and the fields are parsed after the last ') '.
# This loop covers every process, several times per game: it uses expansions
# that are linear in the line length and no here-strings (which bash reads one
# byte per syscall), and redirects stderr once. The glob stops at the PID
# directories: with /stat appended, bash would stat every PID's file twice
# before the read that opens it anyway (a vanished PID fails that read).
# gameboost-tree (src/gameboost-tree.c) does the same walk with the same
# output for about a sixth of the CPU; the loop runs when it is missing or
# gives up (exit status 1, nothing printed).
tree_pids() {
    local pid line head rest ppid i out helper=${BASH_SOURCE[0]%/*}/gameboost-tree
    local -A kids=()
    TREE=()

    # exec: no subshell of its own, which the walk would list (as one with a
    # redirection would be).
    if [ -x "$helper" ] && out=$(exec "$helper" "$@" 2>/dev/null); then
        # shellcheck disable=SC2206 # one PID per line: digits only
        TREE=($out)
        return 0
    fi

    for pid in /proc/[0-9]*; do
        # read returns 1 at EOF (no NUL in the file); line is still filled.
        read -r -d '' line < "$pid/stat"
        head=${line%") "*}       # up to the last ') '
        # After it, by offset: cheaper than removing "$head) " as a prefix
        # pattern. A line without ') ' (empty: gone while reading) leaves
        # nothing, as the kernel always writes one.
        rest=${line:${#head}+2}
        ppid=${rest#* }          # "STATE PPID ..."
        ppid=${ppid%% *}
        [[ $ppid == +([0-9]) ]] || continue   # gone while reading (a glob: =~ compiles its regex every time)
        kids[$ppid]+=" ${pid#/proc/}"
    done 2>/dev/null

    for pid; do [ -d "/proc/$pid" ] && TREE+=("$pid"); done
    for ((i = 0; i < ${#TREE[@]}; i++)); do
        for pid in ${kids[${TREE[i]}]}; do TREE+=("$pid"); done
    done
}

# cgroups already handled (weight set, or warned once that it can't be), and
# the game's cgroups (is_game_cg): a cgroup can be the game's before its
# weight is handled.
declare -A CG_DONE=() GAME_CG=()

# wine_sets_nice PID: true for a Wine process that can set its own thread
# priorities. wineserver maps Windows thread priorities to absolute nice
# values when RLIMIT_NICE lets it (the session grants nice -11, rlimit 31, in
# default.nix), and that overrides any blanket renice. Such processes get only
# the I/O and cgroup boost; everything else keeps nice -11.
wine_sets_nice() {
    local argv0 line soft
    read -r -d '' argv0 2>/dev/null < "/proc/$1/cmdline"
    case $argv0 in
        [A-Za-z]:[\\/]* | wine | wine64 | */wine | */wine64 | *wine-preloader | *wine64-preloader) ;;
        *) return 1 ;;
    esac
    while IFS= read -r line; do
        if [[ $line == "Max nice priority"* ]]; then
            [[ $line =~ ^Max\ nice\ priority\ +([^ ]*) ]]
            soft=${BASH_REMATCH[1]}
            [[ $soft == unlimited ]] || ((soft > 20))
            return
        fi
    done 2>/dev/null < "/proc/$1/limits"
    return 1
}

# cgroup_of PID: REPLY = PID's cgroup v2 path ("0::/path"), read with
# builtins (no sed fork).
cgroup_of() {
    local line
    REPLY=''
    while IFS= read -r line || [ -n "$line" ]; do
        [[ $line == 0::* ]] && { REPLY=${line#0::}; return 0; }
    done 2>/dev/null < "/proc/$1/cgroup"
    return 1
}

# boost_cgroup PID: nice only applies within a cgroup; raise the weight of
# PID's cgroup. The fallback for processes outside the game scope (see
# game_scope), whose own CPUWeight does this. cpu.weight only exists where
# systemd enabled the cpu controller.
boost_cgroup() {
    local cg
    [[ -z ${SCOPED[$1]+x} ]] || return 0
    cgroup_of "$1" && [ -n "$REPLY" ] || return 0
    cg=$REPLY
    GAME_CG[$cg]=1
    [ -z "${CG_DONE[$cg]+x}" ] || return 0
    CG_DONE[$cg]=1
    [[ ${cg##*/} == gameboost-game-*.scope ]] && return 0
    set_saved "/sys/fs/cgroup$cg/cpu.weight" 1000 ||
        echo "gameboost: could not set cpu.weight in $cg (cpu controller off?); CPU weight boost skipped" >&2
}

# mark_game_cgroups ROOT...: the cgroups of ROOT and its descendants count as
# the game's (is_game_cg), without changing anything.
mark_game_cgroups() {
    local pid
    tree_pids "$@"
    for pid in "${TREE[@]}"; do
        cgroup_of "$pid" && [ -n "$REPLY" ] && GAME_CG[$REPLY]=1
    done
    return 0
}

# oom_protect PID: under memory pressure the OOM killer picks another
# process before the game. Only from an inherited default: 0 (started by
# root), 100 (user@.service) or 200 (a user service, systemd's default for
# the units of a user manager); Chromium's and CEF's children set their own,
# higher values. Lowered by 99, not 100, so a lowered value is never one of
# the defaults and a process the game starts later, which inherits it, is
# not lowered twice. Mild on purpose: the compositor keeps its default, and a
# game far below it would outlive the session it runs in. Nothing to
# restore: the value ends with the process.
oom_protect() {
    local adj
    read -r adj 2>/dev/null < "/proc/$1/oom_score_adj" || return 0
    case $adj in 0 | 100 | 200) echo $((adj - 99)) 2>/dev/null > "/proc/$1/oom_score_adj" ;; esac
    return 0
}

set_process_priority() {
    local pid t comm tids=() io_only=()
    local -A seen=()

    for pid; do
        [[ -n ${seen[$pid]+x} ]] && continue
        seen[$pid]=1
        [ -d "/proc/$pid/task" ] || continue

        # wineserver sets its own priority.
        read -r comm 2>/dev/null < "/proc/$pid/comm"
        [[ $comm == wineserver ]] && continue

        oom_protect "$pid"

        # Nice is per thread: include every existing thread.
        if wine_sets_nice "$pid"; then
            for t in /proc/"$pid"/task/*; do
                io_only+=("${t##*/}")
            done
        else
            for t in /proc/"$pid"/task/*; do
                tids+=("${t##*/}")
            done
        fi

        boost_cgroup "$pid"
    done

    [ ${#tids[@]} -gt 0 ] && renice -n -11 -p "${tids[@]}" >/dev/null 2>&1

    tids+=("${io_only[@]}")
    [ ${#tids[@]} -gt 0 ] || return
    # -t: a thread that vanished since the glob doesn't stop the rest
    # (without it ionice stops at the first one).
    ionice -t -c2 -n0 -p "${tids[@]}" >/dev/null 2>&1
}

# The game's processes go into a transient scope of their own,
# gameboost-game-ROOTPID.scope in the user's app.slice, with CPUWeight=1000:
# the weight boost then works without touching Steam's (or the launcher's)
# cgroup, and systemd enables the cpu controller along the way, which a raw
# cpu.weight write needs and a stock user manager doesn't do. Steam follows
# the game by its reaper process, not its cgroup, and pressure-vessel keeps
# the host's cgroup namespace, so moving the processes changes nothing else.
# Steam's own processes stay where they are. Processes the game starts later
# follow with gameboostd's follow-ups (adapt.sh scope) or a cg:PID. The scope
# goes away with its last process: nothing to restore. Without a user
# manager (a game of a system user), or if systemd refuses, boost_cgroup
# raises the weight of the cgroup the game is in, as before.
declare -A SCOPED=()   # PIDs moved (or being moved) into the scope

# owner_of PID: REPLY = "UID GID", the owner of /proc/PID as stat reports it
# (root for a process that is not dumpable, unlike /proc/PID/status). Not
# cached: the owner changes while the task is not dumpable (an exec through
# a setuid or file-capability wrapper), so game_scope, inhibit_idle and
# trim_desktop each ask at their own time, seconds apart.
owner_of() {
    # stderr outside $(): bash then runs stat without a second fork.
    { REPLY=$(stat -c '%u %g' "/proc/$1"); } 2>/dev/null
}

# scope_call UID GID METHOD SIGNATURE ARG...: call the user manager.
scope_call() {
    local uid=$1 gid=$2
    shift 2
    as_user "$uid" "$gid" busctl --user --timeout=2 call org.freedesktop.systemd1 \
        /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager "$@" >/dev/null 2>&1
}

# game_scope ROOT PID...: move PID... into the scope of the game ROOT
# started: the one in $SCOPE, else one a PID of the game is already in (a
# GameBoost restart during the game), else a new one. The scope is
# delegated: systemd only attaches processes to delegated units.
game_scope() {
    local root=$1 uid gid su unit='' pid name cg i
    local -a pids=()
    shift
    owner_of "$root" || return 1
    uid=${REPLY% *} gid=${REPLY#* }
    ((uid >= 1000)) || return 1
    [ -f "$SCOPE" ] && read -r su _ unit < "$SCOPE" && [[ $su == "$uid" ]] || unit=''
    for pid; do
        [[ -z ${SCOPED[$pid]+x} ]] || continue
        IFS= read -r name 2>/dev/null < "/proc/$pid/comm" || continue
        case $name in steam | steamwebhelper) continue ;; esac
        cgroup_of "$pid" || continue
        cg=$REPLY
        # Only the user manager's own processes can be moved by it.
        [[ $cg == /user.slice/user-$uid.slice/user@$uid.service/* ]] || continue
        if [[ ${cg##*/} == gameboost-game-*.scope ]]; then
            [[ -n $unit ]] || { unit=${cg##*/}; printf '%s %s %s\n' "$uid" "$gid" "$unit" > "$SCOPE"; }
            SCOPED[$pid]=1
            continue
        fi
        pids+=("$pid")
    done
    ((${#pids[@]})) || return 0
    # A PID that ended meanwhile fails the whole call: try once more with
    # the living ones.
    for i in 1 2; do
        if [[ -n $unit ]]; then
            scope_call "$uid" "$gid" AttachProcessesToUnit ssau "$unit" '' \
                "${#pids[@]}" "${pids[@]}" && break
        elif scope_call "$uid" "$gid" StartTransientUnit 'ssa(sv)a(sa(sv))' \
            "gameboost-game-$root.scope" fail 5 PIDs au "${#pids[@]}" "${pids[@]}" \
            Slice s app.slice CPUWeight t 1000 Delegate b true \
            Description s 'Game (GameBoost)' 0; then
            unit=gameboost-game-$root.scope
            printf '%s %s %s\n' "$uid" "$gid" "$unit" > "$SCOPE"
            echo "gameboost: game moved into $unit"
            break
        fi
        ((i == 1)) || {
            echo "gameboost: could not move the game into a scope of its own; raising its cgroup's weight instead" >&2
            return 1
        }
        # The recorded scope ended with its last process: start a new one.
        [[ -n $unit && ! -d /sys/fs/cgroup/user.slice/user-$uid.slice/user@$uid.service/app.slice/$unit ]] &&
            unit=''
        for pid in "${!pids[@]}"; do
            [ -d "/proc/${pids[pid]}" ] || unset 'pids[pid]'
        done
        pids=("${pids[@]}")
        ((${#pids[@]})) || return 0
    done
    for pid in "${pids[@]}"; do SCOPED[$pid]=1; done
}

# boost_tree ROOT...: priorities for the game PIDs and all their descendants.
boost_tree() {
    tree_pids "$@"
    game_scope "$1" "${TREE[@]}"
    set_process_priority "${TREE[@]}"
}

# Short EEVDF slice for the render thread. A thread with a shorter slice than
# its competitors gets the CPU back sooner when it wakes; in testing, late
# frames went from 12 to 0 at nice -11. Only one thread may get it: shortening
# every thread made wake-ups about 9x worse. Picked by gameboostd's render
# deadlines (+30 s, +150 s, +600 s), so a long loading phase doesn't decide
# it: the busiest SCHED_OTHER thread of the game's processes, preferring known
# engine render-thread names and skipping known helper threads. The pick is
# kept in $RENDER ("TID STARTTIME OLDSLACK"); a later pick keeps it unless it
# is gone, below RENDER_MIN_BUSY, or another thread is RENDER_SWITCH times
# busier, and then gives it its default slice and timer slack back. Nothing
# to restore at the end: the thread ends with the game.
RENDER_SLICE_NS=500000   # default slice is 1.6-3 ms depending on the kernel
RENDER_SAMPLE_S=3
RENDER_MIN_BUSY=20       # percent of one CPU over the sample
RENDER_SWITCH=15         # tenths: 1.5 times busier

# starttime_of TID: REPLY = TID's start time (field 22 of its stat), which
# tells a thread from a later one with the same id.
starttime_of() {
    local line head rest
    local -a f
    read -r line 2>/dev/null < "/proc/$1/stat" || return 1
    head=${line%") "*}
    rest=${line#"$head") }
    set -f
    # shellcheck disable=SC2206 # word splitting is the point
    f=($rest)
    set +f
    REPLY=${f[19]-}
    [[ -n $REPLY ]]
}

boost_render_thread() {
    local pid t tid name line head rest policy run state d best='' best_name='' best_d=0 pref='' pref_name='' pref_d=0 engine
    local old='' old_start='' old_slack='' old_d=-1 slack
    local -a f
    local -A t0=()

    # Not with sched_ext: its scheduler decides slices itself.
    read -r state 2>/dev/null < /sys/kernel/sched_ext/state && [[ $state == enabled ]] && return

    # The thread picked earlier, if it still runs.
    if read -r old old_start old_slack 2>/dev/null < "$RENDER" &&
        ! { starttime_of "$old" && [[ $REPLY == "$old_start" ]]; }; then
        old=''
    fi

    # Threads come and go: read errors are expected, so stderr is
    # redirected once per loop.
    for pid; do
        for t in /proc/"$pid"/task/*; do
            read -r run _ < "$t/schedstat" && t0[$t]=$run
        done
    done 2>/dev/null
    sleep "$RENDER_SAMPLE_S"
    [ -f "$FLAG" ] || return

    for t in "${!t0[@]}"; do
        read -r run _ < "$t/schedstat" || continue
        d=$((run - t0[$t]))
        [[ $t == */task/"$old" ]] && old_d=$d
        # A thread no busier than both picks so far can change neither:
        # skip its comm read (most threads of a game are idle).
        ((d > best_d || d > pref_d)) || continue
        read -r name < "$t/comm" || continue
        case $name in
            wineserver | dxvk-shader* | dxvk-submit | dxvk-queue | dxvk-frame | vkd3d* | *Worker* | *worker* | TaskGraph* | *Pool*) continue ;;
            RenderThread* | RHIThread | UnityGfxDevice*) engine=1 ;;
            *) engine=0 ;;
        esac
        # Only a thread busier than the pick so far can change it: the
        # policy check (a stat read and split) is skipped for the rest.
        ((d > best_d || (engine && d > pref_d))) || continue
        # Policy is field 41 of stat; comm may contain spaces, so count
        # from the last ')' (field 3 onward). Split with set -f (no
        # globbing); bash would read a here-string one byte per syscall.
        read -r line < "$t/stat" || continue
        head=${line%") "*}
        rest=${line#"$head") }
        set -f
        # shellcheck disable=SC2206 # word splitting is the point
        f=($rest)
        set +f
        policy=${f[38]}
        [[ $policy == 0 ]] || continue

        ((engine && d > pref_d)) && { pref=$t pref_name=$name pref_d=$d; }
        ((d > best_d)) && { best=$t best_name=$name best_d=$d; }
    done 2>/dev/null
    [ -n "$pref" ] && { best=$pref best_name=$pref_name best_d=$pref_d; }

    ((best_d * 100 >= RENDER_MIN_BUSY * RENDER_SAMPLE_S * 1000000000)) || return
    tid=${best##*/}
    [[ $tid == "$old" ]] && return
    # Keep the earlier pick while it is busy enough and not clearly beaten.
    if [[ -n $old ]] && ((old_d * 100 >= RENDER_MIN_BUSY * RENDER_SAMPLE_S * 1000000000)) &&
        ((best_d * 10 < old_d * RENDER_SWITCH)); then
        return
    fi
    read -r slack 2>/dev/null < "/proc/$tid/timerslack_ns" || return
    [ -d "$best" ] && chrt -o -T "$RENDER_SLICE_NS" -p 0 "$tid" >/dev/null 2>&1 || return
    echo 1 > "/proc/$tid/timerslack_ns" 2>/dev/null   # minimum timer slack
    starttime_of "$tid" && printf '%s %s %s\n' "$tid" "$REPLY" "$slack" > "$RENDER"
    # The earlier pick goes back to the default slice (runtime 0) and its
    # own timer slack; chrt keeps its nice value.
    if [[ -n $old ]]; then
        chrt -o -T 0 -p 0 "$old" >/dev/null 2>&1
        [[ $old_slack == +([0-9]) ]] && echo "$old_slack" > "/proc/$old/timerslack_ns" 2>/dev/null
    fi
    echo "gameboost: render thread $tid ($best_name): slice ${RENDER_SLICE_NS} ns${old:+ (was $old)}"
}

# The maintenance gate only blocks new runs; an upgrade, GC or optimise that
# is already running would keep taking cores, memory bandwidth and I/O beside
# the game. Freeze the whole slice: systemd refuses to freeze single units
# that are inactive or have a job queued, and units started into a frozen
# slice start frozen. The freeze reply waits until the cgroup is frozen, so it
# runs in the background; if the game ended meanwhile (exit.sh's thaw may
# have come first), thaw again.
freeze_maintenance() {
    systemctl is-active --quiet background.slice || return 0
    : > "$FROZEN"
    {
        systemctl freeze background.slice
        [ -f "$FLAG" ] || systemctl thaw background.slice
    } 2>/dev/null &
}

# is_game_cg PATH: PATH (relative to /sys/fs/cgroup) is, or contains, a game
# cgroup (from boost_tree or mark_game_cgroups), or a game scope.
is_game_cg() {
    local k
    [[ ${1##*/} == gameboost-game-*.scope ]] && return 0
    for k in "${!GAME_CG[@]}"; do [[ $k == "$1" || $k == "$1"/* ]] && return 0; done
    return 1
}

# Thunderbird and qBittorrent get only CPU time the game leaves free:
# CPUWeight=idle on their unit (cpu.idle=1: the cgroup is SCHED_IDLE),
# through their user manager, so a daemon-reload (a rebuild, Home Manager)
# doesn't undo it. Without the user manager, raw writes: cpu.idle, with
# cpu.weight 1 as the fallback without it; weight first, since the kernel
# rejects weight writes on an idle cgroup (and exit.sh restores newest first,
# so idle goes back to 0 before the weight). Matched by cgroup, since the
# processes are the wrappers' .thunderbird-wr and .qbittorrent-wr. Runs after
# boost_tree so game cgroups are skipped.
deprioritize_background() {
    local cg uid
    for cg in /sys/fs/cgroup/user.slice/user-*.slice/user@*.service/app.slice/app-*[tT]hunderbird* \
              /sys/fs/cgroup/user.slice/user-*.slice/user@*.service/app.slice/app-*[qQ][bB]ittorrent*; do
        [ -d "$cg" ] || continue   # an unmatched glob stays literal
        is_game_cg "${cg#/sys/fs/cgroup}" && continue
        uid=${cg#*/user@}
        uid=${uid%%.service/*}
        gid_of "$uid" && set_unit_prop "$uid:$REPLY" "${cg##*/}" CPUWeight idle && continue
        set_saved "$cg/cpu.weight" 1
        set_saved "$cg/cpu.idle" 1
    done
}

# Nix builds started by hand (nixos-rebuild, nix build) run in nix-daemon's
# builds.slice (default.nix), a sibling of the game's user.slice that
# competes with it at equal weight: its SCHED_BATCH and idle I/O class
# (nix.nix) don't help across slices. CPUWeight=idle on the slice gives
# builds only CPU time the game leaves free (cpu.idle only counts against a
# cgroup's siblings, so it has to be set at this level, not on the service in
# it); it keeps a minimal weight, so a build holding a lock still moves.
demote_nix_daemon() {
    set_unit_prop system builds.slice CPUWeight idle
}

# x3d_frequency_cpus: REPLY = the CPUs of the L3 domain with the smaller
# cache on a dual-CCD X3D part (the frequency CCD; amd_x3d_vcache drives the
# choice between the two); false on any other CPU.
x3d_frequency_cpus() {
    local d list size f
    local -A sizes=()
    for f in /sys/bus/platform/drivers/amd_x3d_vcache/*:*; do
        [ -e "$f" ] && break
    done
    [ -e "$f" ] || return 1
    for d in /sys/devices/system/cpu/cpu[0-9]*/cache/index3; do
        { read -r list < "$d/shared_cpu_list" && read -r size < "$d/size"; } 2>/dev/null || continue
        size=${size%K}
        [[ $size == +([0-9]) ]] && sizes[$list]=$size
    done
    ((${#sizes[@]} == 2)) || return 1
    local -a lists=("${!sizes[@]}")
    local a=${sizes[${lists[0]}]} b=${sizes[${lists[1]}]}
    ((a != b)) || return 1
    if ((a < b)); then REPLY=${lists[0]}; else REPLY=${lists[1]}; fi
}

# The screen doesn't dim, lock or suspend while a game runs, also when it is
# played with a controller only: SDL games inhibit idle on their own, Wine
# and many others don't. gameboost-inhibit@UID holds the desktop's idle
# inhibitions as the game's user until exit.sh stops it.
#
# inhibit_idle PID UNIT...: start gameboost-inhibit@UID for PID's user (uid
# >= 1000) in the same systemctl call as UNIT... (main's game target), which
# starts each unit in turn even when one fails: one exec for all of them.
inhibit_idle() {
    local pid=$1 uid
    shift
    if owner_of "$pid"; then
        uid=${REPLY% *}
        ((uid >= 1000)) && set -- "$@" "gameboost-inhibit@$uid.service"
    fi
    (($#)) || return 0
    systemctl start --no-block "$@" 2>/dev/null
}

# Background work (maintenance, nix builds) stays off the V-Cache CCD the
# game is steered to (amd_x3d_mode), where it would evict the game's cache
# lines. Does nothing on other CPUs.
confine_background() {
    x3d_frequency_cpus || return 0
    set_unit_prop system nix-daemon.service AllowedCPUs "$REPLY"
    set_unit_prop system background.slice AllowedCPUs "$REPLY"
}

# Move other apps' cold memory into zram while the game loads, instead of the
# kernel doing it mid-game under pressure, and again when the game stalls on
# memory (gameboostd's memory pressure trigger). Run at SCHED_IDLE; the
# compression cost lands on otherwise idle CPU time. 25% of each app the
# first time, 10% after that, so an app the user switches to is not paged out
# again and again. Returns 1 when less than RECLAIM_MIN was eligible:
# gameboostd stops the trigger after a few of those in a row.
# A run stops after RECLAIM_BUDGET_S, so a starved one doesn't hold up the
# verbs queued behind it (adapt.sh runs one at a time).
RECLAIM_MIN=$((256 * 1024 * 1024))
RECLAIM_BUDGET_S=20
RECLAIMED=/run/gameboost/reclaimed

reclaim_idle_apps() {
    local cg cur div=4 total=0 start=$SECONDS
    [ -e "$RECLAIMED" ] && div=10
    : > "$RECLAIMED"
    for cg in /sys/fs/cgroup/user.slice/user-*.slice/user@*.service/app.slice/*/; do
        [ -f "$FLAG" ] || return 0
        ((SECONDS - start < RECLAIM_BUDGET_S)) || break
        cg=${cg%/}
        is_game_cg "${cg#/sys/fs/cgroup}" && continue   # the game and Steam's scope
        read -r cur 2>/dev/null < "$cg/memory.current" || continue
        ((cur > 64 * 1024 * 1024)) || continue
        total=$((total + cur))
        # MGLRU picks the coldest pages, and swappiness=200 makes them
        # anonymous memory (to zram) rather than the app's code. EAGAIN
        # when it can't reclaim that much is harmless and not retried.
        echo "$((cur / div)) swappiness=200" > "$cg/memory.reclaim" 2>/dev/null
    done
    ((total >= RECLAIM_MIN))
}

# Steam games run inside Steam's own cgroup, which reclaim_idle_apps skips as
# a whole. Its largest idle part is Steam's web helper (library, store,
# friends; often a few hundred MB): page out just those processes into zram,
# never the game's. Only when the helper shares a game's cgroup; otherwise the
# cgroup reclaim covered it. Run by gameboostd 90 s in, once the helper has
# finished the launch UI and the overlay setup, so what goes out stays out;
# the first overlay open afterwards is a little slower. It runs at SCHED_IDLE
# and can be starved for a while, so game mode is checked again right before.
pageout_steam_helper() {
    local p name cg line pids=()
    [ -f "$FLAG" ] || return 0
    # The PID directories only, as in tree_pids.
    for p in /proc/[0-9]*; do
        IFS= read -r name < "$p/comm" || continue
        [[ $name == steamwebhelper ]] || continue
        pids+=("${p#/proc/}")
    done 2>/dev/null
    ((${#pids[@]})) || return 0
    cg=
    while IFS= read -r line || [ -n "$line" ]; do
        [[ $line == 0::* ]] && { cg=${line#0::}; break; }
    done 2>/dev/null < "/proc/${pids[0]}/cgroup"
    [ -n "$cg" ] && is_game_cg "$cg" || return 0
    [ -f "$FLAG" ] || return 0
    "${BASH_SOURCE[0]%/*}/gameboost-pageout" "${pids[@]}" >/dev/null 2>&1
}

# KWin effects that cost during a game: shakecursor checks every pointer
# motion (thousands per second with a 1-8 kHz mouse), fullscreen animates the
# game's mode switch, and each scripted effect has its own JS engine.
TRIM_EFFECTS=(shakecursor fullscreen maximize windowaperture dimscreen startupfeedback)

# trim_plasma UID GID: unload TRIM_EFFECTS and the freespacenotifier kded
# module (a disk check every minute) in UID's session. Only what was loaded is
# recorded, so exit.sh loads exactly that and an effect turned off in System
# Settings stays off. An effect is recorded before it is unloaded, so a call
# that times out but still happens is restored too (loading a loaded effect
# is harmless).
#
# Which effects are loaded comes from one read of KWin's loadedEffects
# property ('as N "a" "b"…'), the same list isEffectLoaded checks, instead of
# one isEffectLoaded call per effect. KWin has no call that unloads or loads
# several effects at once, so those stay one call each. No answer (KWin not
# running or not answering) means nothing is unloaded, as before.
trim_plasma() {
    local uid=$1 gid=$2 e r
    [ -f "$FLAG" ] || return 0
    r=$(exec 2>/dev/null; as_user "$uid" "$gid" busctl --user --timeout=2 get-property org.kde.KWin /Effects org.kde.kwin.Effects loadedEffects)
    for e in "${TRIM_EFFECTS[@]}"; do
        [ -f "$FLAG" ] || return 0
        [[ $r == *" \"$e\""* ]] || continue
        echo "effect $e" >> "$DESKTOP"
        as_user "$uid" "$gid" busctl --user --timeout=2 call org.kde.KWin /Effects org.kde.kwin.Effects unloadEffect s "$e" >/dev/null 2>&1
    done
    [ -f "$FLAG" ] || return 0
    # Recorded before it is unloaded too, if it is loaded ("as N "a" "b"…").
    r=$(exec 2>/dev/null; as_user "$uid" "$gid" busctl --user --timeout=2 call org.kde.kded6 /kded org.kde.kded6 loadedModules)
    [[ $r == *'"freespacenotifier"'* ]] || return 0
    echo "kded freespacenotifier" >> "$DESKTOP"
    as_user "$uid" "$gid" busctl --user --timeout=2 call org.kde.kded6 /kded org.kde.kded6 unloadModule s freespacenotifier >/dev/null 2>&1
}

# nixpkgs gives kwin_wayland CAP_SYS_NICE, so KWin raises its own priority;
# cosmic-comp gets no such wrapper and stays at nice 0 while the game runs at
# -11. Above the game's, so the compositor is not the one left waiting when
# the CPU is contended.
COMPOSITOR_NICE=-15

# nixpkgs wraps cosmic-comp (makeBinaryWrapper), so the running compositor is
# bin/.cosmic-comp-wrapped and its comm, cut to 15 characters, is
# .cosmic-comp-wr. exit.sh matches the same two names.
is_cosmic_comp() {
    case $1 in cosmic-comp | .cosmic-comp-wr) return 0 ;; *) return 1 ;; esac
}

# trim_cosmic UID: renice UID's cosmic-comp to COMPOSITOR_NICE, every thread
# (nice is per thread), recording each process's previous nice value first
# so exit.sh can put it back. One already at or above COMPOSITOR_NICE is left
# alone; no cosmic-comp (another session type) is a no-op.
trim_cosmic() {
    local p name pid owner line head rest t tids
    local -a f
    for p in /proc/[0-9]*; do   # the PID directories only, as in tree_pids
        IFS= read -r name < "$p/comm" || continue
        is_cosmic_comp "$name" || continue
        pid=${p#/proc/}
        # The greeter runs its own cosmic-comp as cosmic-greeter.
        owner=$(stat -c %u "/proc/$pid") || continue
        ((owner == $1)) || continue
        # Nice is field 19 of stat, counted from the last ') ' as in
        # boost_render_thread.
        read -r line < "/proc/$pid/stat" || continue
        head=${line%") "*}
        rest=${line#"$head") }
        set -f
        # shellcheck disable=SC2206 # word splitting is the point
        f=($rest)
        set +f
        [[ ${f[16]} == ?(-)+([0-9]) ]] || continue
        ((f[16] > COMPOSITOR_NICE)) || continue
        [ -f "$FLAG" ] || return 0
        echo "nice $pid ${f[16]}" >> "$DESKTOP"
        tids=()
        for t in /proc/"$pid"/task/*; do tids+=("${t##*/}"); done
        renice -n "$COMPOSITOR_NICE" -p "${tids[@]}" >/dev/null
    done 2>/dev/null
    return 0
}

# trim_desktop PID: adjust the session of PID's user for the game, per
# GAMEBOOST_DESKTOP (trim_plasma, trim_cosmic); $DESKTOP records the user and
# what was changed, for exit.sh's restore_desktop. A record left by a run
# whose exit.sh never ran is kept: the desktop is still adjusted, and redoing
# it would now record the adjusted state as the original. It runs in the
# background, in start.sh's process group, which gameboostd stops before it
# runs exit.sh; the lock (dropped by the kernel with the process) makes
# restore_desktop wait for it all the same, and the FLAG checks stop it once
# game mode has ended.
trim_desktop() {
    local uid gid
    # Stilra has no compositor trim. The system-wide game tuning still runs.
    case ${GAMEBOOST_DESKTOP-} in plasma | cosmic) ;; *) return 0 ;; esac
    exec 8> "$DESKTOP.lock"
    flock 8
    [ -f "$FLAG" ] || return 0
    [ -f "$DESKTOP" ] && return 0
    owner_of "$1" || return 0
    uid=${REPLY% *} gid=${REPLY#* }
    ((uid >= 1000)) || return 0
    printf '%s %s\n' "$uid" "$gid" > "$DESKTOP"
    case $GAMEBOOST_DESKTOP in
        plasma) trim_plasma "$uid" "$gid" ;;
        cosmic) trim_cosmic "$uid" ;;
    esac
}

# The system-wide part, done again after a resume or an AC change (adapt.sh):
# each write is idempotent, and set_saved keeps the first original.
apply_system() {
    local laptop=0
    is_laptop && laptop=1   # one scan of the power supplies for both checks
    if ((!laptop)); then
        disable_sata_power_management
        disable_nvme_power_management
        disable_pcie_power_management
    fi

    # Laptops on battery keep their power profile: only the priority boost
    # applies. Checked at game start, after a resume, and when AC is plugged
    # in during the game (adapt.sh ac undoes this part when it is pulled).
    if ((!laptop)) || on_ac; then
        set_cpu_performance
        # The services lact_switches_profiles and hold_wakeup_latency check,
        # in one call. Not before set_cpu_performance: its hold start can
        # take up to 5 s, in which lactd or gameboost-pmqos may change state.
        # Without the latency limit, lactd alone is asked live.
        [[ ${GAMEBOOST_PMQOS-} == 1 ]] && fetch_active lactd.service gameboost-pmqos.service
        set_gpu_performance
        hold_wakeup_latency
    fi
}

# Counters for exit.sh's session line, once per game mode: uptime, the
# system's pressure stall totals (µs) and swap traffic (pages).
write_session() {
    local up line r k cpu='' mem='' io='' sin='' sout=''
    [ -e "$SESSION" ] && return 0
    read -r up _ < /proc/uptime || return 0
    for r in cpu memory io; do
        while read -r k line; do
            [[ $k == some ]] || continue
            line=${line##*total=}
            case $r in cpu) cpu=$line ;; memory) mem=$line ;; io) io=$line ;; esac
        done 2>/dev/null < "/proc/pressure/$r"
    done
    # Each key is listed once: stop at the second, less than halfway down.
    while read -r k line; do
        case $k in pswpin) sin=$line ;; pswpout) sout=$line ;; *) continue ;; esac
        [[ -n $sin && -n $sout ]] && break
    done < /proc/vmstat
    printf 'up=%s cpu=%s memory=%s io=%s pswpin=%s pswpout=%s\n' \
        "$up" "$cpu" "$mem" "$io" "$sin" "$sout" > "$SESSION"
}

summary() {
    echo "gameboost: applied $N_APPLIED, failed $N_FAILED"
}

# The synchronous part: gameboostd's deadlines bring the rest (adapt.sh:
# render pick, pageout, memory reclaim, resume), and it boosts game
# processes started later itself.
main() {
    [ -d "${STATE%/*}" ] || mkdir -p "${STATE%/*}"
    # exit.sh restores exactly what is listed here; an empty file means
    # "nothing was changed", not "start.sh never ran".
    : >> "$STATE"
    load_saved
    write_session

    boost_tree "$@"
    apply_system

    # After the boost, which never waits for these; anything that can block
    # runs in the background. The game target and the idle inhibitor are
    # started together (inhibit_idle).
    inhibit_idle "$1" gameboost-game.target
    freeze_maintenance
    deprioritize_background
    demote_nix_daemon
    confine_background
    ( chrt -i -p 0 "$BASHPID" >/dev/null 2>&1; reclaim_idle_apps ) &
    trim_desktop "$1" &
    summary
}

# Sourced by adapt.sh (as a library) and tests/records.sh.
[[ ${BASH_SOURCE[0]} != "$0" ]] || main "$@"
