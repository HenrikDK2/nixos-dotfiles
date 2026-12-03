# shellcheck shell=bash
# Sourced by notify.sh and gameboost-status: what to call the game. Steam's
# name for its AppId (the "name" in the game's appmanifest, in any Steam
# library of the user's), else the program name gameboostd put in the flag.

# home_of UID: REPLY = UID's home directory (from /etc/passwd).
home_of() {
    local uid home
    while IFS=: read -r _ _ uid _ _ home _; do
        [[ $uid == "$1" ]] && { REPLY=$home; return 0; }
    done < /etc/passwd
    return 1
}

# vdf_value LINE KEY: REPLY = VALUE of a '"KEY"  "VALUE"' line (Valve's KeyValues
# text format, as in libraryfolders.vdf and appmanifest_*.acf), with its \\
# and \" escapes undone.
vdf_value() {
    local key value
    # Most lines are other keys: skip them before the here-string, which
    # costs a pipe per line. A line without '"KEY"' can't have it as its key.
    [[ $1 == *"\"$2\""* ]] || return 1
    read -r key value <<< "$1"
    [[ $key == "\"$2\"" && $value == \"*\" ]] || return 1
    value=${value#\"}
    value=${value%\"}
    value=${value//\\\\/$'\1'}
    value=${value//\\\"/\"}
    REPLY=${value//$'\1'/\\}
}

# steam_name HOME APPID: REPLY = Steam's name for APPID; false if no library
# of HOME's Steam has it installed (a non-Steam shortcut never does).
steam_name() {
    local home=$1 id=$2 root lib line
    local -a libs=()
    [[ $id =~ ^[1-9][0-9]{0,9}$ ]] || return 1
    for root in "$home/.local/share/Steam" "$home/.steam/steam"; do
        [ -d "$root/steamapps" ] || continue
        # ~/.steam/steam is usually a symlink to the first: its libraries
        # would only come again, after the same ones.
        ((${#libs[@]})) && [[ $root -ef ${libs[0]} ]] && continue
        libs+=("$root")
        while IFS= read -r line; do
            vdf_value "$line" path && libs+=("$REPLY")
        done 2>/dev/null < "$root/steamapps/libraryfolders.vdf"
    done
    for lib in "${libs[@]}"; do
        [ -f "$lib/steamapps/appmanifest_$id.acf" ] || continue
        while IFS= read -r line; do
            vdf_value "$line" name && return 0
        done 2>/dev/null < "$lib/steamapps/appmanifest_$id.acf"
    done
    return 1
}

# game_name UID APPID EXE: REPLY = the name to show, printable and at most 64
# characters, never cut inside a UTF-8 character (notify-send drops invalid
# UTF-8: the hooks run with LC_ALL=C, where a slice counts bytes); false if
# there is none.
game_name() {
    local name=''
    home_of "$1" && steam_name "$REPLY" "$2" && name=$REPLY
    [[ -n $name ]] || name=$3
    name=${name//[[:cntrl:]]/}
    local LC_ALL=C.UTF-8
    REPLY=${name:0:64}
    [[ -n $REPLY ]]
}
