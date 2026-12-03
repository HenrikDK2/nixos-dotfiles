# shellcheck shell=bash disable=SC2034 # pp_* are read by the sourcing script
# Sourced by start.sh, exit.sh and gameboost-status: reading amdgpu's
# pp_power_profile_mode, whose layout depends on the SMU generation, and
# reading sysfs values back (read_value).
#
# Every generation prints "INDEX NAME" pairs, the active one marked with '*'
# (attached to the name, or a separate word before the ':'):
#   one pair per row (smu11/smu13.0.0/smu14, vega10/20, smu10, smu7):
#       0 BOOTUP_DEFAULT*:
#       1 3D_FULL_SCREEN :
#       3          VIDEO *:   8   ...        (smu7)
#   only the profiles the ASIC maps, no ':' (vangogh, renoir APUs); the
#   kernel's default, BOOTUP_DEFAULT (0), is then not listed and nothing
#   carries a '*': the active profile is that default.
#   all pairs on one line (smu13.0.7):
#       0 BOOTUP_DEFAULT  1 3D_FULL_SCREEN* 2 POWER_SAVING   3 VIDEO         * ...
# The index is the kernel's PP_SMC_POWER_PROFILE_* value.

# PP_SMC_POWER_PROFILE_* in enum order (amdgpu_pp_profile_name).
PP_NAMES=(BOOTUP_DEFAULT 3D_FULL_SCREEN POWER_SAVING VIDEO VR COMPUTE CUSTOM WINDOW_3D CAPPED UNCAPPED)

# PP_INDEX[NAME]: NAME's enum value, for a lookup per word instead of a scan
# of PP_NAMES. -g: global even if this file is sourced inside a function.
declare -gA PP_INDEX=()
pp_build_index() {
    local i
    for i in "${!PP_NAMES[@]}"; do PP_INDEX[${PP_NAMES[i]}]=$i; done
}
pp_build_index

# pp_name_index NAME: REPLY = NAME's enum value; false for an unknown name.
pp_name_index() {
    # An empty subscript is an error for an associative array.
    [[ -n $1 && -n ${PP_INDEX[$1]+x} ]] || return 1
    REPLY=${PP_INDEX[$1]}
}

# pp_profile FILE: parse FILE and set
#   pp_idx     index to write for 3D_FULL_SCREEN, or '' if not offered
#   pp_cur     index of the active profile, or '' unless exactly one is marked
#   pp_layout  rows (one pair per line), line (all on one), or unknown
# A pair whose index is not its name's enum value is not trusted: nothing is
# reported for the whole file.
pp_profile() {
    local w name i n pairs stars=0 cur='' bad=0 zero=0 REPLY
    local -a tok=()
    pp_idx='' pp_cur='' pp_layout=unknown

    # Each line straight into its words (a last line without a newline
    # included), rather than a line and then a here-string per line.
    while read -ra tok || ((${#tok[@]})); do
        n=${#tok[@]} pairs=0
        for ((i = 0; i + 1 < n; i++)); do
            [[ ${tok[i]} == +([0-9]) ]] || continue
            w=${tok[i + 1]}
            name=${w%:}
            name=${name%\*}
            pp_name_index "$name" || continue
            ((REPLY == 10#${tok[i]})) || bad=1
            pairs=$((pairs + 1))
            ((REPLY)) || zero=1
            [[ $name == 3D_FULL_SCREEN ]] && pp_idx=$REPLY
            if [[ $w == *\** || ${tok[i + 2]-} == \** ]]; then
                cur=$REPLY
                stars=$((stars + 1))
            fi
            i=$((i + 1))   # skip the name
        done
        ((pairs)) || continue
        if ((pairs > 1)); then pp_layout=line; else pp_layout=rows; fi
    done 2>/dev/null < "$1" || :   # unreadable: nothing found

    ((bad)) && pp_idx=''
    ((bad)) && return 0
    if ((stars == 1)); then
        pp_cur=$cur
    elif ((stars == 0 && !zero)) && [[ $pp_layout == rows ]]; then
        pp_cur=0   # BOOTUP_DEFAULT, unlisted on these APUs (see above)
    fi
    return 0
}

# read_value FILE: REPLY = FILE's value in the form it is written: the first
# line without surrounding blanks, the selected word of a "a [b] c" list, and
# for amdgpu's pp_power_profile_mode the active profile's index. False if FILE
# can't be read or, for the profile, the active one is unclear. start.sh reads
# back its writes with it and exit.sh compares with it, so both agree on what
# a value is.
read_value() {
    local line=''
    if [[ $1 == */pp_power_profile_mode ]]; then
        pp_profile "$1"
        [[ -n $pp_cur ]] || return 1
        REPLY=$pp_cur
        return 0
    fi
    { read -r line || [[ -n $line ]]; } 2>/dev/null < "$1" || return 1
    if [[ $line == *\[*\]* ]]; then
        line=${line#*\[}
        line=${line%%\]*}
    fi
    REPLY=$line
}
