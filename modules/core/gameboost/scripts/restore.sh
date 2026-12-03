# shellcheck shell=bash
# Sourced by exit.sh and adapt.sh: putting back what start.sh recorded in
# $STATE (set by the sourcing script).

# read_value, shared with start.sh.
# shellcheck source=gpu.sh
. "${BASH_SOURCE[0]%/*}/gpu.sh"

RESTORED=0 LEFT=0 FAILED=0
CLEAN=()   # "FILE<TAB>VALUE<TAB>VALUE": at the original value after the restore

# restore_state [GLOB]: put back every file in $STATE (matching GLOB) whose
# value is still the one start.sh wrote. Each file once, newest record first,
# so the GPU profile goes back while the level is still "manual", then the
# level. Records stay: exit.sh removes $STATE afterwards, and adapt.sh (AC
# pulled during the game) keeps them for a later re-apply.
#
# Records are "FILE<TAB>ORIGINAL<TAB>APPLIED": ORIGINAL counts only on a
# file's first record ("-": unreadable), APPLIED only on its last ("-": the
# write did not take). A value someone else set during the game (LACT,
# power-profiles-daemon, the user) is left alone. "FILE=VALUE" records from an
# older start.sh are restored unconditionally.
restore_state() {
    local glob=${1-*} line f o a cur i n=0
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
        # shellcheck disable=SC2053 # a pattern
        [[ $f == $glob ]] || continue
        o=${orig[$f]} a=${applied[$f]}
        [[ $a == - || $o == - ]] && continue   # never written, or no original
        read_value "$f" || continue   # gone (the game's cgroup): nothing to undo
        cur=$REPLY
        [[ $cur == "$o" ]] && { CLEAN+=("$f"$'\t'"$o"$'\t'"$o"); continue; }
        if [[ $a != '?' && $cur != "$a" ]]; then
            echo "<4>gameboost: $f changed during the game ($a -> $cur), leaving it"
            LEFT=$((LEFT + 1))
            continue
        fi
        if echo "$o" 2>/dev/null > "$f" && read_value "$f" && [[ $REPLY == "$o" ]]; then
            RESTORED=$((RESTORED + 1))
            CLEAN+=("$f"$'\t'"$o"$'\t'"$o")
        else
            echo "<4>gameboost: could not restore $f to $o"
            FAILED=$((FAILED + 1))
        fi
    done
}

# restore_units: put back the unit properties start.sh changed at runtime
# ($UNITS: "MANAGER<TAB>UNIT<TAB>PROP<TAB>ORIGINAL", the first record of each
# property counts; an empty ORIGINAL resets it). A unit that is gone (a
# closed app's scope) has nothing to restore. Runtime properties also go
# away at reboot by themselves.
restore_units() {
    local m unit prop orig key dir
    local -A seen=()
    [ -f "$UNITS" ] || return 0
    while IFS=$'\t' read -r m unit prop orig; do
        key=$m/$unit/$prop
        [[ -n $prop && -z ${seen[$key]+x} ]] || continue
        seen[$key]=1
        if unit_ctl "$m" set-property --runtime "$unit" "$prop=$orig" 2>/dev/null; then
            RESTORED=$((RESTORED + 1))
            # set-property also left a runtime drop-in with the value, which
            # would override a later change of the unit's configuration until
            # reboot. The value stays applied without it, and a change of the
            # configuration comes with the daemon-reload that drops it.
            # Right away rather than all at once after the loop: a later
            # set-property can hang (a user manager in the middle of a
            # logout) until gameboostd kills exit.sh, and a drop-in left
            # behind would stay until reboot.
            if [[ $m == system ]]; then
                dir=/run/systemd/system.control
            else
                dir=/run/user/${m%:*}/systemd/user.control
            fi
            rm -f "$dir/$unit.d/50-$prop.conf"
            rmdir "$dir/$unit.d" 2>/dev/null
        elif [[ $(unit_ctl "$m" show -p LoadState --value "$unit" 2>/dev/null) == loaded ]]; then
            echo "<4>gameboost: could not restore $prop of $unit to '$orig'"
            FAILED=$((FAILED + 1))
        fi
    done < "$UNITS"
}
