# gameboost-status: is game mode on, for which game, and what GameBoost changed.
#   gameboost-status [--verify]
# --verify (no game running): check that what the last game mode changed is
# still as it was restored; lists each value changed since and exits 1.

flag=${GAMEBOOST_FLAG:-/run/gameboost/running.flag}
state=${GAMEBOOST_STATE:-/run/gameboost/state}
run=${state%/*}

# read_value, from the package (default.nix puts its path in GPU_SH): the
# form start.sh records values in.
# shellcheck source=/dev/null
. "$GPU_SH"

# current FILE: REPLY = the file's value now; "?" if it can't be read,
# "gone" if it no longer exists. In REPLY rather than printed: a $(...) per
# file would fork.
current() {
    read_value "$1" && return 0
    if [[ -e $1 ]]; then
        REPLY='?'
    else
        REPLY=gone
    fi
}

# verify: each file of the last restore ($run/state.last) against the
# original it was restored to.
verify() {
    local line file value now bad=0
    local -A seen=()
    if [[ ! -s $run/state.last ]]; then
        echo "GameBoost: nothing restored since boot"
        return 0
    fi
    while IFS= read -r line; do
        if [[ $line == *$'\t'*$'\t'* ]]; then
            file=${line%%$'\t'*} value=${line#*$'\t'} value=${value%$'\t'*}
        else
            file=${line%=*} value=${line##*=}
        fi
        [[ -n $file && -z ${seen[$file]+x} ]] || continue
        seen[$file]=1
        [[ $value == - || ! -e $file ]] && continue
        current "$file"
        now=$REPLY
        [[ $now == "$value" ]] && continue
        ((bad++)) || echo "GameBoost: changed since the last restore (restored -> now):"
        printf '  %-48s %s -> %s\n' "${file#/sys/}" "$value" "$now"
    done < "$run/state.last"
    ((bad)) && return 1
    echo "GameBoost: everything is as the last restore left it"
}

# The flag goes away when game mode ends: opened once, so a game ending
# right now reads as no game, not as an error.
if ! exec 3< "$flag"; then
    echo "GameBoost: no game running"
    systemctl is-active --quiet gameboost.service 2>/dev/null ||
        echo "  (gameboost.service is not running)"
    [[ ${1-} == --verify ]] && { verify; exit; }
    exit 0
fi 2>/dev/null
if [[ ${1-} == --verify ]]; then
    echo "GameBoost: a game is running; --verify checks the restore after it ends" >&2
    exit 2
fi

pid='' since='' appid='' exe='' cmd=''
while IFS='=' read -r key value; do
    case $key in
        pid) pid=$value ;;
        since) since=$value ;;
        appid) appid=$value ;;
        exe) exe=$value ;;
        cmd) cmd=$value ;;
    esac
done <&3
exec 3<&-

# game_name, from the package (default.nix puts its path in STEAM_SH).
# shellcheck source=/dev/null
. "$STEAM_SH"

echo "GameBoost: game mode"
if [[ $since =~ ^[0-9]+$ ]]; then
    printf '  since:    %(%F %T)T (%d min)\n' "$since" "$(((EPOCHSECONDS - since) / 60))"
fi
owner=$(stat -c %u "/proc/$pid" 2>/dev/null) || owner=$UID
game_name "$owner" "$appid" "$exe" && echo "  game:     $REPLY"
if [[ $pid =~ ^[0-9]+$ ]]; then
    if [[ -d /proc/$pid ]]; then alive=running; else alive=gone; fi
    echo "  tracking: PID $pid ($alive)"
fi
[[ $appid =~ ^[1-9][0-9]*$ ]] && echo "  steam:    AppId $appid"
# The command line is arbitrary process data: no terminal control bytes
# (ESC, BEL...). Byte-wise (C locale), so UTF-8 game names stay readable.
printable() {
    local LC_ALL=C
    REPLY=${1//[[:cntrl:]]/?}
}
printable "$cmd"
cmd=$REPLY
[[ -n $cmd ]] && echo "  command:  ${cmd:0:200}"

# gameboost-hold's StatusText says what it holds or why it let go. A release
# counts only if the hold was taken during this game mode: the unit keeps an
# earlier game's exit status.
hold_state='' hold_exit='' hold_text='' hold_start=''
while IFS='=' read -r key value; do
    case $key in
        ActiveState) hold_state=$value ;;
        ExecMainStatus) hold_exit=$value ;;
        StatusText) hold_text=$value ;;
        ExecMainStartTimestamp) hold_start=${value#@} ;;
    esac
done < <(systemctl show --timestamp=unix -p ActiveState -p ExecMainStatus -p StatusText \
    -p ExecMainStartTimestamp gameboost-hold.service 2>/dev/null)
if [[ $hold_state == active ]]; then
    echo "  power:    performance profile held through power-profiles-daemon"
    [[ -n $hold_text && $hold_text != "holding performance" ]] && echo "            ($hold_text)"
elif [[ $hold_exit == 3 && $hold_start =~ ^[0-9]+$ && $since =~ ^[0-9]+$ ]] &&
    ((hold_start >= since)); then
    echo "  power:    performance hold ${hold_text:-released by a profile change}"
fi
if systemctl is-active --quiet gameboost-pmqos.service 2>/dev/null; then
    echo "  cpu idle: deep C-states blocked (PM QoS limit held)"
fi
if systemctl is-active --quiet gameboost-game.target 2>/dev/null; then
    echo "  stopped:  what gameboost-idle.target starts (printing) until the game ends"
elif [[ -s ${state%/*}/cups ]]; then
    echo "  printing: CUPS stopped until the game ends"
fi
if [[ $(systemctl show -p FreezerState --value background.slice 2>/dev/null) == frozen ]]; then
    echo "  maintenance: background.slice frozen until the game ends"
fi
# The desktop record: "UID GID", then "effect|kded|nice NAME VALUE" lines.
if [[ -s $run/desktop ]]; then
    declare -A dcount=()
    while read -r kind _; do
        case $kind in effect | kded | nice) dcount[$kind]=$((${dcount[$kind]-0} + 1)) ;; esac
    done < "$run/desktop"
    d=''
    [[ -n ${dcount[effect]-} ]] && d+=", ${dcount[effect]} KWin effects unloaded"
    [[ -n ${dcount[kded]-} ]] && d+=", ${dcount[kded]} kded modules unloaded"
    [[ -n ${dcount[nice]-} ]] && d+=", compositor priority lowered"
    [[ -n $d ]] && echo "  desktop:  ${d#, }"
fi
if [[ -s ${state%/*}/scope ]] && read -r _ _ scope < "${state%/*}/scope"; then
    echo "  scope:    the game runs in $scope (CPUWeight=1000)"
fi
# Unit properties changed for the game: "MANAGER<TAB>UNIT<TAB>PROP<TAB>ORIGINAL".
if [[ -s ${state%/*}/units ]]; then
    declare -A useen=()
    while IFS=$'\t' read -r m unit prop orig; do
        [[ -n $prop && -z ${useen[$m/$unit/$prop]+x} ]] || continue
        useen[$m/$unit/$prop]=1
        [[ $m == system ]] && who='' || who=" (user ${m%:*})"
        printf '  unit:     %s %s: %s -> set for the game%s\n' "$unit" "$prop" "${orig:-default}" "$who"
    done < "${state%/*}/units"
fi

[[ -s $state ]] || exit 0

# Originals (first entry per file wins), grouped so per-CPU and per-device
# files print once: cpu*/cpufreq/scaling_governor  powersave -> performance (x16)
declare -A seen=() count=() orig=() now=()
order=()
# Records are "FILE<TAB>ORIGINAL<TAB>APPLIED", or "FILE=VALUE" from an older
# start.sh.
while IFS= read -r line; do
    if [[ $line == *$'\t'*$'\t'* ]]; then
        file=${line%%$'\t'*} value=${line#*$'\t'} value=${value%$'\t'*}
    else
        file=${line%=*} value=${line##*=}
    fi
    [[ -n $file && -z ${seen[$file]+x} ]] || continue
    seen[$file]=1
    key=$file
    [[ $key =~ ^/sys/devices/system/cpu/cpu[0-9]+/cpufreq/(.+)$ ]] && key="cpu*/cpufreq/${BASH_REMATCH[1]}"
    [[ $key =~ ^/sys/bus/pci/devices/[^/]+/power/control$ ]] && key='pci */power/control'
    [[ $key =~ ^/sys/class/scsi_host/host[0-9]+/ ]] && key="scsi host*/${file##*/}"
    [[ $key =~ ^/sys/class/nvme/nvme[0-9]+/ ]] && key="nvme*/power/${file##*/}"
    if [[ -z ${count[$key]+x} ]]; then
        order+=("$key")
        count[$key]=0
        orig[$key]=$value
        current "$file"
        now[$key]=$REPLY
    fi
    count[$key]=$((count[$key] + 1))
done < "$state"

echo "  changed (original -> now):"
for key in "${order[@]}"; do
    n=${count[$key]}
    if ((n > 1)); then n=" (x$n)"; else n=''; fi
    printf '    %-48s %s -> %s%s\n' "${key#/sys/}" "${orig[$key]}" "${now[$key]}" "$n"
done
