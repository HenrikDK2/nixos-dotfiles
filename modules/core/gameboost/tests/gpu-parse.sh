# Checks gpu.sh's pp_profile against the fixtures; run by default.nix's
# checkPhase as: bash tests/gpu-parse.sh scripts/gpu.sh tests
set -u
# shellcheck source=../scripts/gpu.sh
. "$1"
fail=0
expect() { # FILE DIR IDX CUR LAYOUT
    pp_profile "$2/$1"
    if [[ $pp_idx != "$3" || $pp_cur != "$4" || $pp_layout != "$5" ]]; then
        echo "FAIL $1: got idx=$pp_idx cur=$pp_cur layout=$pp_layout, want idx=$3 cur=$4 layout=$5"
        fail=1
    fi
}
d=$2
expect pp_power_profile_mode.smu11 "$d" 1 0 rows
expect pp_power_profile_mode.smu13_0_0 "$d" 1 0 rows
expect pp_power_profile_mode.smu13_0_7 "$d" 1 3 line
expect pp_power_profile_mode.smu7 "$d" 1 3 rows
# APUs list only mapped profiles: BOOTUP_DEFAULT (0) is active but unlisted.
expect pp_power_profile_mode.vangogh "$d" 1 0 rows
expect pp_power_profile_mode.renoir-custom "$d" 1 6 rows
# No '*' although BOOTUP_DEFAULT is listed: the active profile is unknown.
sed 's/\*/ /' "$d/pp_power_profile_mode.smu11" > "${TMPDIR:-/tmp}/nostar"
expect nostar "${TMPDIR:-/tmp}" 1 '' rows
# An index that is not its name's enum value: not trusted.
sed 's/2 POWER_SAVING/5 POWER_SAVING/' "$d/pp_power_profile_mode.smu13_0_7" > "${TMPDIR:-/tmp}/badindex"
expect badindex "${TMPDIR:-/tmp}" '' '' line
exit "$fail"
