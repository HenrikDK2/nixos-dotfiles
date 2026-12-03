# Round trip of the restore records: start.sh's set_saved writes them,
# exit.sh's restore_state reads them. Plain files stand in for sysfs.
#   bash tests/records.sh SCRIPT_DIR
set -u
dir=$1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

check() { # check NAME ACTUAL EXPECTED
    if [[ $2 != "$3" ]]; then
        printf 'FAIL %s: got [%s], want [%s]\n' "$1" "$2" "$3"
        fail=1
    fi
}
val() { local v; read -r v < "$1"; printf '%s' "$v"; }

printf 'x\n' > "$tmp/a"            # restored
printf 'default [low] high\n' > "$tmp/b"   # a "[x]" list: original is "low"
printf '1\n' > "$tmp/c"            # changed during the game: left alone
printf 'same\n' > "$tmp/d"         # original equals the applied value
printf '7\n' > "$tmp/e"            # gone at restore time (a game's cgroup)
mkdir "$tmp/f"                     # a write that fails
printf '9\n' > "$tmp/g"            # an old "FILE=VALUE" record

(
    . "$dir/start.sh"
    STATE=$tmp/state
    : > "$STATE"
    set_saved "$tmp/a" y
    set_saved "$tmp/a" y           # again (resume): no second record
    set_saved "$tmp/b" high
    set_saved "$tmp/c" 2
    set_saved "$tmp/d" same
    set_saved "$tmp/e" 8
    set_saved "$tmp/f" on 2>/dev/null && echo "FAIL f: write into a directory took"
    echo "applied=$N_APPLIED failed=$N_FAILED"
) > "$tmp/out"
printf '%s=5\n' "$tmp/g" >> "$tmp/state"

check start-counts "$(cat "$tmp/out")" "applied=6 failed=1"
check records "$(cut -f1 "$tmp/state" | sed "s|^$tmp/||; s|=5$||" | tr '\n' ' ')" "a b c d e f f g "
check a-applied "$(val "$tmp/a")" y
check b-original "$(grep "^$tmp/b" "$tmp/state" | cut -f2)" low
check f-failed "$(grep "^$tmp/f" "$tmp/state" | tail -n1 | cut -f3)" -

printf '3\n' > "$tmp/c"
rm "$tmp/e"
printf '0\n' > "$tmp/g"

run_restore() {
    (
        . "$dir/exit.sh"
        STATE=$tmp/state
        restore_state
        echo "restored=$RESTORED left=$LEFT failed=$FAILED"
    )
}
out=$(run_restore)
check exit-counts "${out##*$'\n'}" "restored=3 left=1 failed=0"
check exit-log "$(grep -c 'changed during the game' <<< "$out")" 1
check a "$(val "$tmp/a")" x
check b "$(val "$tmp/b")" low
check c "$(val "$tmp/c")" 3
check d "$(val "$tmp/d")" same
check g "$(val "$tmp/g")" 5

# A second run (the first was killed before removing $STATE) changes nothing.
out=$(run_restore)
check rerun-counts "${out##*$'\n'}" "restored=0 left=1 failed=0"

# Unit properties: set_unit_prop records the original once, before the
# change; restore_units puts back the first record of each property. A fake
# unit_ctl keeps the properties in files ($tmp/u/UNIT.PROP).
mkdir "$tmp/u"
printf 'loaded\n' > "$tmp/u/a.service.LoadState"
printf '[not set]\n' > "$tmp/u/a.service.CPUWeight"
printf 'loaded\n' > "$tmp/u/b.slice.LoadState"
printf '0-7\n' > "$tmp/u/b.slice.AllowedCPUs"
fake_ctl='
unit_ctl() {
    local m=$1 cmd=$2 p unit
    shift 2
    case $cmd in
        show)
            unit=${!#}
            while (($# > 1)); do
                [[ $1 == -p ]] && { p=$2; printf "%s=%s\n" "$p" "$(cat "$tmp/u/$unit.$p" 2>/dev/null)"; shift; }
                shift
            done ;;
        set-property)
            [[ $1 == --runtime ]] || return 1
            [ -f "$tmp/u/$2.LoadState" ] || return 1
            printf "%s\n" "${3#*=}" > "$tmp/u/$2.${3%%=*}"
            echo "$m" >> "$tmp/u/managers" ;;
    esac
}'
(
    . "$dir/start.sh"
    eval "$fake_ctl"
    UNITS=$tmp/units
    set_unit_prop system a.service CPUWeight idle
    set_unit_prop system a.service CPUWeight idle   # again: one record
    set_unit_prop 1000:100 b.slice AllowedCPUs 8-15
    set_unit_prop system gone.service CPUWeight idle && echo "FAIL gone: set"
)
check unit-records "$(cut -f1-4 "$tmp/units" | tr '\t\n' ',;')" "system,a.service,CPUWeight,;1000:100,b.slice,AllowedCPUs,0-7;"
check unit-a-set "$(val "$tmp/u/a.service.CPUWeight")" idle
check unit-b-set "$(val "$tmp/u/b.slice.AllowedCPUs")" 8-15
out=$(
    . "$dir/exit.sh"
    eval "$fake_ctl"
    UNITS=$tmp/units
    restore_units
    echo "restored=$RESTORED failed=$FAILED"
)
check unit-restore-counts "$out" "restored=2 failed=0"
check unit-a-restored "$(val "$tmp/u/a.service.CPUWeight")" ''
check unit-b-restored "$(val "$tmp/u/b.slice.AllowedCPUs")" 0-7
check unit-manager "$(tail -n1 "$tmp/u/managers")" 1000:100

exit "$fail"
