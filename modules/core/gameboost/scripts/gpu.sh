# shellcheck shell=bash disable=SC2034 # pp_* are read by the sourcing script
# Sourced by start.sh and gameboost-status: reading amdgpu's
# pp_power_profile_mode, whose layout depends on the SMU generation.
#
# Every generation prints "INDEX NAME" pairs, the active one marked with '*'
# (attached to the name, or a separate word before the ':'):
#   one pair per row (smu11/smu13.0.0/smu14, vega10/20, smu10, smu7):
#       0 BOOTUP_DEFAULT*:
#       1 3D_FULL_SCREEN :
#       3          VIDEO *:   8   ...        (smu7)
#   all pairs on one line (smu13.0.7):
#       0 BOOTUP_DEFAULT  1 3D_FULL_SCREEN* 2 POWER_SAVING   3 VIDEO         * ...
# The index is the kernel's PP_SMC_POWER_PROFILE_* value.

# PP_SMC_POWER_PROFILE_* in enum order (amdgpu_pp_profile_name).
PP_NAMES=(BOOTUP_DEFAULT 3D_FULL_SCREEN POWER_SAVING VIDEO VR COMPUTE CUSTOM WINDOW_3D CAPPED UNCAPPED)

# pp_name_index NAME: REPLY = NAME's enum value; false for an unknown name.
pp_name_index() {
    local i
    for i in "${!PP_NAMES[@]}"; do
        [[ ${PP_NAMES[i]} == "$1" ]] && { REPLY=$i; return 0; }
    done
    return 1
}

# pp_profile FILE: parse FILE and set
#   pp_idx     index to write for 3D_FULL_SCREEN, or '' if not offered
#   pp_cur     index of the active profile, or '' unless exactly one is marked
#   pp_layout  rows (one pair per line), line (all on one), or unknown
# A pair whose index is not its name's enum value is not trusted: nothing is
# reported for the whole file.
pp_profile() {
    local line w name i n pairs stars=0 cur='' bad=0 REPLY
    local -a tok
    pp_idx='' pp_cur='' pp_layout=unknown

    while IFS= read -r line || [[ -n $line ]]; do
        read -ra tok <<< "$line"
        n=${#tok[@]} pairs=0
        for ((i = 0; i + 1 < n; i++)); do
            [[ ${tok[i]} == +([0-9]) ]] || continue
            w=${tok[i + 1]}
            name=${w%:}
            name=${name%\*}
            pp_name_index "$name" || continue
            ((REPLY == 10#${tok[i]})) || bad=1
            pairs=$((pairs + 1))
            [[ $name == 3D_FULL_SCREEN ]] && pp_idx=$REPLY
            if [[ $w == *\** || ${tok[i + 2]-} == \** ]]; then
                cur=$REPLY
                stars=$((stars + 1))
            fi
            i=$((i + 1))   # skip the name
        done
        ((pairs)) || continue
        if ((pairs > 1)); then pp_layout=line; else pp_layout=rows; fi
    done 2>/dev/null < "$1"

    ((bad)) && pp_idx=''
    ((bad)) && return 0
    ((stars == 1)) && pp_cur=$cur
    return 0
}
