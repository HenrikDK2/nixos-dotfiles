# shellcheck shell=bash
# Sourced by exit.sh and adapt.sh: putting back what start.sh recorded in
# $STATE (set by the sourcing script).

# read_value, shared with start.sh.
# shellcheck source=gpu.sh
. "${BASH_SOURCE[0]%/*}/gpu.sh"

RESTORED=0 LEFT=0 FAILED=0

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
