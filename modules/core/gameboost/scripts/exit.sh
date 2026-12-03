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
FLAG=$RUN/running.flag

# as_user, shared by the hook scripts.
# shellcheck source=session.sh
. "${BASH_SOURCE[0]%/*}/session.sh"
# read_value, shared with start.sh.
# shellcheck source=gpu.sh
. "${BASH_SOURCE[0]%/*}/gpu.sh"

RESTORED=0 LEFT=0 FAILED=0

# restore_state: put back every file in $STATE whose value is still the one
# start.sh wrote. Each file once, newest record first, so the GPU profile goes
# back while the level is still "manual", then the level.
#
# Records are "FILE<TAB>ORIGINAL<TAB>APPLIED": ORIGINAL counts only on a
# file's first record ("-": unreadable), APPLIED only on its last ("-": the
# write did not take). A value someone else set during the game (LACT,
# power-profiles-daemon, the user) is left alone. "FILE=VALUE" records from an
# older start.sh are restored unconditionally.
restore_state() {
    local line f o a cur i n=0
    local -a files=()
    local -A orig=() applied=() last=()

    [ -f "$STATE" ] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line == *$'\t'*$'\t'* ]]; then
            f=${line%%$'\t'*} a=${line##*$'\t'}
            o=${line#*$'\t'} o=${o%$'\t'*}
        elif [[ $line == ?*=* ]]; then
            f=${line%=*} o=${line##*=} a='?'
        else
            continue
        fi
        [[ -n ${orig[$f]+x} ]] || orig[$f]=$o
        applied[$f]=$a
        last[$f]=$n
        files[n++]=$f
    done < "$STATE"

    for ((i = n - 1; i >= 0; i--)); do
        f=${files[i]}
        ((last[$f] == i)) || continue
        o=${orig[$f]} a=${applied[$f]}
        [[ $a == - || $o == - ]] && continue   # never written, or no original
        read_value "$f" || continue   # gone (the game's cgroup): nothing to undo
        cur=$REPLY
        [[ $cur == "$o" ]] && continue
        if [[ $a != '?' && $cur != "$a" ]]; then
            echo "<4>gameboost: $f changed during the game ($a -> $cur), leaving it"
            LEFT=$((LEFT + 1))
            continue
        fi
        if echo "$o" 2>/dev/null > "$f" && read_value "$f" && [[ $REPLY == "$o" ]]; then
            RESTORED=$((RESTORED + 1))
        else
            echo "<4>gameboost: could not restore $f to $o"
            FAILED=$((FAILED + 1))
        fi
    done
}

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
    local d pid comm uid line pfx home ppid pcomm head rest kill=()
    local -A busy=() infra=()

    sleep 3   # the normal teardown first
    for d in /proc/[0-9]*; do
        pid=${d#/proc/}
        IFS= read -r comm < "$d/comm" || continue
        if [[ $comm == gamescopereaper ]]; then
            # Only when its gamescope is gone, and only a user's.
            read -r _ uid _ < <(grep -m1 '^Uid:' "$d/status") || continue
            ((uid >= 1000)) || continue
            read -r line < "$d/stat" || continue
            head=${line%") "*} rest=${line#"$head") }
            ppid=${rest#* } ppid=${ppid%% *}
            IFS= read -r pcomm < "/proc/$ppid/comm"
            [[ $pcomm == gamescope* ]] || kill+=("$pid")
            continue
        fi
        pfx='' home=''
        while IFS= read -r -d '' line; do
            case $line in
                WINEPREFIX=?*) pfx=${line#WINEPREFIX=}; break ;;
                HOME=?*) home=${line#HOME=} ;;
            esac
        done < "$d/environ"
        if [[ -z $pfx ]]; then
            [[ -n $home && ($comm == *.exe || $WINE_INFRA == *" $comm "*) ]] || continue
            pfx=$home/.wine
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
# the restart doesn't leave two such threads. The marker is "TID STARTTIME".
reset_render_thread() {
    local tid start line head rest
    local -a f
    read -r tid start _ 2>/dev/null < "$RENDER" || return 0
    [[ $tid =~ ^[0-9]+$ ]] || return 0
    read -r line 2>/dev/null < "/proc/$tid/stat" || return 0
    head=${line%") "*} rest=${line#"$head") }
    set -f
    # shellcheck disable=SC2206 # word splitting is the point
    f=($rest)
    set +f
    [[ ${f[19]-} == "$start" ]] || return 0   # the PID was reused
    chrt -o -T 0 -p 0 "$tid" >/dev/null 2>&1
    return 0
}

# Start the CUPS units start.sh stopped (socket first, then the service if
# cupsd was running).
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

main() {
    # Nothing to do without game mode or a record (ExecStopPost runs after
    # every stop).
    [ -e "$FLAG" ] || [ -s "$STATE" ] || [ -e "$CUPS_STOPPED" ] || [ -e "$FROZEN" ] ||
        [ -e "$DESKTOP" ] || return 0

    # Both are harmless when not running, or not installed.
    systemctl stop --no-block gameboost-hold.service gameboost-pmqos.service 2>/dev/null

    restore_state
    reset_render_thread
    rm -f "$STATE" "$RENDER"
    echo "gameboost: restored $RESTORED, left $LEFT, failed $FAILED"

    ( chrt -i -p 0 "$BASHPID" >/dev/null 2>&1; cleanup_lingering ) &

    thaw_maintenance
    start_cups
    # The upgrade and maintenance gates stay closed until here: through the
    # restores, the thaw and the CUPS start.
    rm -f "$FLAG"
    resume_deferred_upgrade
    # Last, so a slow session bus delays nothing else.
    restore_desktop
}

# Sourced by tests/records.sh for restore_state.
[[ ${BASH_SOURCE[0]} != "$0" ]] || main "$@"
