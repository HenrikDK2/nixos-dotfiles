#!/bin/bash

# Undo what start.sh recorded. Run by gameboostd when game mode ends, at its
# startup for records an earlier run left, and by ExecStopPost after a crash
# or a stop. Reads no environment and decides nothing: only the records say
# what to restore. Each record is removed only after its restore, and each
# restore can run again, so a run that is killed midway is finished by the
# next one.

RUN=/run/gameboost
# Original values saved by start.sh.
STATE=$RUN/state
# CUPS units start.sh stopped for the game.
CUPS_STOPPED=$RUN/cups
# start.sh froze background.slice.
FROZEN=$RUN/frozen
# The user and the desktop parts start.sh unloaded.
DESKTOP=$RUN/desktop
# The render thread start.sh picked.
RENDER=$RUN/render
# Unit properties start.sh changed.
UNITS=$RUN/units
# The game's transient scope.
SCOPE=$RUN/scope
# start.sh's counters at the start of game mode.
SESSION=$RUN/session
# The records of the last restore, for gameboost-status --verify.
LAST=$RUN/state.last
FLAG=$RUN/running.flag

# as_user, shared by the hook scripts.
# shellcheck source=session.sh
. "${BASH_SOURCE[0]%/*}/session.sh"
# restore_state, shared with adapt.sh.
# shellcheck source=restore.sh
. "${BASH_SOURCE[0]%/*}/restore.sh"

# Wine leftovers of the game: a prefix whose processes are all its own
# infrastructure (wineserver, services.exe, winedevice.exe, ...) once the
# game is gone. Another game or app in the same prefix keeps it all alive. A
# prefix is known from WINEPREFIX in a process's environment ($HOME/.wine
# without one, for a Wine process), and compared by the directory's identity:
# wineserver is shared per directory, whatever spelling (a trailing "/", a
# symlink) each process got.
WINE_INFRA=' wineserver services.exe winedevice.exe plugplay.exe explorer.exe rpcss.exe svchost.exe tabtip.exe conhost.exe '

# prefix_key DIR: REPLY = DIR's device:inode, or DIR without trailing slashes
# if it can't be read.
declare -A PREFIX_KEYS=()
prefix_key() {
    local d=$1
    if [[ -z ${PREFIX_KEYS[$1]+x} ]]; then
        if ! PREFIX_KEYS[$1]=$(stat -L -c %d:%i -- "$1" 2>/dev/null); then
            while [[ $d == ?*/ ]]; do d=${d%/}; done
            PREFIX_KEYS[$1]=$d
        fi
    fi
    REPLY=${PREFIX_KEYS[$1]}
}

cleanup_lingering() {
    local d pid comm k uid line pfx home ppid pcomm head rest kill=() procs=()
    local -A busy=() infra=() wineprefix=()

    sleep 3   # the normal teardown first
    # The processes to look at, listed once: the grep below and the loop read
    # the same ones, and one that starts later is not looked at, as with a
    # single walk.
    procs=(/proc/[0-9]*)
    # Every process's WINEPREFIX ("/proc/PID" -> prefix) from one grep over
    # all environments, which stops at a file's first match: a loop in bash
    # over each process's variables costs hundreds of ms on a desktop. -a:
    # never a "Binary file matches" line instead of the variable. Unlike
    # "read -d ''", grep -z also takes a last variable without its NUL; only
    # a process that rewrote its own environment has one.
    while IFS= read -r -d '' line; do
        d=${line%%:*}
        wineprefix[${d%/environ}]=${line#*:WINEPREFIX=}
    done < <(LC_ALL=C grep -a -z -m1 -H '^WINEPREFIX=.' "${procs[@]/%//environ}" 2>/dev/null)
    for d in "${procs[@]}"; do
        pid=${d#/proc/}
        IFS= read -r comm < "$d/comm" || continue
        if [[ $comm == gamescopereaper ]]; then
            # Only when its gamescope is gone, and only a user's.
            k='' uid=''
            while read -r k uid _; do
                [[ $k == Uid: ]] && break
            done < "$d/status"
            [[ $k == Uid: ]] || continue
            ((uid >= 1000)) || continue
            read -r line < "$d/stat" || continue
            head=${line%") "*} rest=${line#"$head") }
            ppid=${rest#* } ppid=${ppid%% *}
            IFS= read -r pcomm < "/proc/$ppid/comm"
            [[ $pcomm == gamescope* ]] || kill+=("$pid")
            continue
        fi
        if [[ $comm == *.exe || $WINE_INFRA == *" $comm "* ]]; then
            # A Wine process (a few per prefix) is looked up in its own
            # environment, not in the grep's copy from a moment ago: these
            # are the processes that may be ended, and one that has execed or
            # taken a reused PID since is still filed under its own prefix.
            # Without WINEPREFIX, $HOME/.wine.
            pfx='' home=''
            while IFS= read -r -d '' line; do
                case $line in
                    WINEPREFIX=?*) pfx=${line#WINEPREFIX=}; break ;;
                    HOME=?*) home=${line#HOME=} ;;
                esac
            done < "$d/environ"
            if [[ -z $pfx ]]; then
                [[ -n $home ]] || continue
                pfx=$home/.wine
            fi
        else
            # Any other process only keeps its prefix busy.
            pfx=${wineprefix[$d]-}
            [[ -n $pfx ]] || continue
        fi
        prefix_key "$pfx"
        if [[ $WINE_INFRA == *" $comm "* ]]; then
            infra[$REPLY]+=" $pid"
        else
            busy[$REPLY]=1
        fi
    done 2>/dev/null

    for pfx in "${!infra[@]}"; do
        [[ -n ${busy[$pfx]+x} ]] && continue
        # shellcheck disable=SC2206 # a list of pids
        kill+=(${infra[$pfx]})
    done
    ((${#kill[@]})) || return 0
    [ -e "$FLAG" ] && return 0   # a game started meanwhile
    echo "gameboost: ending lingering game processes: ${kill[*]}"
    kill -TERM "${kill[@]}" 2>/dev/null
    sleep 2
    kill -KILL "${kill[@]}" 2>/dev/null
    return 0
}

# The render thread start.sh gave a short slice, if it still runs (GameBoost
# stopped or restarted mid-game): back to the default slice, so a pick after
# the restart doesn't leave two such threads, and its own timer slack back.
# The marker is "TID STARTTIME OLDSLACK" (see boost_render_thread).
reset_render_thread() {
    local tid start slack line head rest
    local -a f
    read -r tid start slack _ 2>/dev/null < "$RENDER" || return 0
    [[ $tid =~ ^[0-9]+$ ]] || return 0
    read -r line 2>/dev/null < "/proc/$tid/stat" || return 0
    head=${line%") "*} rest=${line#"$head") }
    set -f
    # shellcheck disable=SC2206 # word splitting is the point
    f=($rest)
    set +f
    [[ ${f[19]-} == "$start" ]] || return 0   # the PID was reused
    chrt -o -T 0 -p 0 "$tid" >/dev/null 2>&1
    [[ $slack =~ ^[0-9]+$ ]] && echo "$slack" 2>/dev/null > "/proc/$tid/timerslack_ns"
    return 0
}

# Start the CUPS units an older start.sh stopped (socket first, then the
# service if cupsd was running); CUPS now follows gameboost-idle.target.
start_cups() {
    local units=()
    [ -f "$CUPS_STOPPED" ] || return 0
    mapfile -t units < "$CUPS_STOPPED"
    ((${#units[@]})) && systemctl start --no-block "${units[@]}" 2>/dev/null
    rm -f "$CUPS_STOPPED"
}

# Thaw the maintenance start.sh froze, before a deferred upgrade starts into
# the slice.
thaw_maintenance() {
    [ -f "$FROZEN" ] || return 0
    systemctl thaw background.slice 2>/dev/null
    rm -f "$FROZEN"
}

# Undo exactly what start.sh's trim_desktop recorded: load again the KWin
# effects and kded modules it unloaded (recorded only under Plasma), and put
# cosmic-comp back at its previous nice value, every thread. If the session is
# gone, the calls fail, which is harmless: the next login loads everything
# anyway. A PID that is no longer cosmic-comp (the compositor restarted) is
# skipped: the new one started at its normal priority.
restore_desktop() {
    local uid gid kind name value t tids
    # Waits for a trim_desktop that is still running (see start.sh), or
    # another exit.sh. Bounded: the record is kept for the next run.
    exec 8> "$DESKTOP.lock"
    if ! flock -w 5 8; then
        echo "<4>gameboost: desktop record busy, restoring it next time"
        return 0
    fi
    [ -f "$DESKTOP" ] || return 0
    {
        read -r uid gid _
        while read -r kind name value; do
            case $kind in
                effect) as_user "$uid" "$gid" busctl --user --timeout=2 call org.kde.KWin /Effects org.kde.kwin.Effects loadEffect s "$name" ;;
                kded) as_user "$uid" "$gid" busctl --user --timeout=2 call org.kde.kded6 /kded org.kde.kded6 loadModule s "$name" ;;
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
# skipped it and left this marker) starts now. running.flag was removed just
# before, so the upgrade gate lets it through. Only when the game ended: not
# when GameBoost itself is stopping or restarting (or crashed) while the game
# may still run; the marker then waits for the next game exit.
resume_deferred_upgrade() {
    [ -e /run/nixos-upgrade.deferred ] || return 0
    systemctl is-active --quiet gameboost.service || return 0
    rm -f /run/nixos-upgrade.deferred
    systemctl start --no-block nixos-upgrade.service 2>/dev/null
}

# log_session: one line on the game mode that ends: how long, the time the
# system stalled on CPU, memory and I/O, swap traffic, and the temperatures
# now (CPU and GPU sensors). Fields that can't be read are left out.
# join SEP WORD...: REPLY = the words separated by SEP.
join() {
    local sep=$1
    shift
    printf -v REPLY "%s$sep" "$@"
    REPLY=${REPLY%"$sep"}
}

log_session() {
    local up k v r line t name temp out=() temps=()
    local -A s=()
    [ -f "$SESSION" ] || return 0
    read -r line < "$SESSION" || return 0
    for k in $line; do s[${k%%=*}]=${k#*=}; done
    read -r up _ < /proc/uptime || return 0
    up=${up%.*}
    [[ ${s[up]-} == +([0-9.]) ]] && out+=("$(((up - ${s[up]%.*}) / 60)) min")
    local stalls=()
    for r in cpu memory io; do
        [[ ${s[$r]-} == +([0-9]) ]] || continue
        while read -r k line; do
            [[ $k == some ]] || continue
            v=${line##*total=}
            [[ $v == +([0-9]) ]] && stalls+=("$r $(((v - s[$r]) / 1000)) ms")
        done 2>/dev/null < "/proc/pressure/$r"
    done
    ((${#stalls[@]})) && join ', ' "${stalls[@]}" && out+=("stalled: $REPLY")
    while read -r k v; do
        case $k in
            pswpin) [[ ${s[pswpin]-} == +([0-9]) ]] && out+=("swap in $(((v - s[pswpin]) * 4 / 1024)) MiB") ;;
            pswpout) [[ ${s[pswpout]-} == +([0-9]) ]] && out+=("swap out $(((v - s[pswpout]) * 4 / 1024)) MiB") ;;
        esac
    done < /proc/vmstat
    for t in /sys/class/hwmon/hwmon*; do
        read -r name 2>/dev/null < "$t/name" || continue
        case $name in k10temp | coretemp | zenpower | amdgpu | nvme) ;; *) continue ;; esac
        read -r temp 2>/dev/null < "$t/temp1_input" || continue
        [[ $temp == +([0-9]) ]] && temps+=("$name $((temp / 1000)) C")
    done
    ((${#temps[@]})) && join ', ' "${temps[@]}" && out+=("now: $REPLY")
    ((${#out[@]})) && join '; ' "${out[@]}" && echo "gameboost: game mode: $REPLY"
    rm -f "$SESSION"
}

# Undo order across the records: the power hold and PM QoS go first, so the
# CPU settings restored next aren't fought by them; the sysfs values, the
# unit properties and the render thread next; CUPS and other idle units
# with gameboost-idle.target; the maintenance thaw before the gates open
# (running.flag); the desktop last, since a slow session bus may stall it.
main() {
    # Nothing to do without game mode or a record (ExecStopPost runs after
    # every stop).
    [ -e "$FLAG" ] || [ -s "$STATE" ] || [ -e "$CUPS_STOPPED" ] || [ -e "$FROZEN" ] ||
        [ -e "$DESKTOP" ] || [ -e "$UNITS" ] ||
        systemctl is-active --quiet gameboost-game.target 2>/dev/null || return 0

    # Harmless when not running, or not installed.
    systemctl stop --no-block gameboost-hold.service gameboost-pmqos.service \
        'gameboost-inhibit@*.service' 2>/dev/null
    # Stops gameboost-game.target, and starts what game mode stopped (CUPS).
    systemctl start --no-block gameboost-idle.target 2>/dev/null

    log_session
    restore_state
    restore_units
    reset_render_thread
    # For gameboost-status --verify: the files now at their original value,
    # restored or found so; not those left alone or failed.
    [ -s "$STATE" ] && printf '%s\n' "${CLEAN[@]}" > "$LAST"
    # The reclaim marker too: the next game's first reclaim takes 25% again.
    rm -f "$STATE" "$RENDER" "$UNITS" "$SCOPE" "$RUN/reclaimed"
    echo "gameboost: restored $RESTORED, left $LEFT, failed $FAILED"

    ( chrt -i -p 0 "$BASHPID" >/dev/null 2>&1; cleanup_lingering ) &

    thaw_maintenance
    start_cups
    # The upgrade and maintenance gates stay closed until here: through the
    # restores and the thaw.
    rm -f "$FLAG"
    resume_deferred_upgrade
    # Last, so a slow session bus delays nothing else.
    restore_desktop
}

# Sourced by tests/records.sh for restore_state.
[[ ${BASH_SOURCE[0]} != "$0" ]] || main "$@"
