# shellcheck shell=bash
# Sourced by start.sh, exit.sh and notify.sh: D-Bus calls into the desktop
# user's session, and the power supply checks.

# as_user UID GID CMD...: run CMD as the user, on their session bus.
as_user() {
    local uid=$1 gid=$2
    shift 2
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" DISPLAY=:0 \
        setpriv --reuid="$uid" --regid="$gid" --init-groups "$@"
}

# is_laptop: the system runs on a battery of its own. A power_supply of type
# Battery whose scope is not "Device" (a mouse's, a controller's, a
# headset's battery is scope Device). Names vary (BAT0, BATT, CMB0, ...).
is_laptop() {
    local d type scope
    for d in /sys/class/power_supply/*; do
        type='' scope=''
        read -r type 2>/dev/null < "$d/type" || continue
        [[ $type == Battery ]] || continue
        read -r scope 2>/dev/null < "$d/scope"
        [[ $scope == Device ]] || return 0
    done
    return 1
}

# on_ac: running on external power (systemd's own check: Mains, USB-C and
# other supplies with online=1). Unknown counts as AC.
on_ac() {
    systemd-ac-power 2>/dev/null
    (($? != 1))
}

# gid_of UID: REPLY = UID's primary group (from /etc/passwd).
gid_of() {
    local uid gid
    while IFS=: read -r _ _ uid gid _; do
        [[ $uid == "$1" ]] && { REPLY=$gid; return 0; }
    done < /etc/passwd
    return 1
}

# unit_ctl MANAGER ARG...: systemctl ARG... for the system manager (MANAGER
# "system") or a user's ("UID:GID", as that user on their bus).
unit_ctl() {
    local m=$1
    shift
    if [[ $m == system ]]; then
        systemctl "$@"
    else
        XDG_RUNTIME_DIR=/run/user/${m%:*} as_user "${m%:*}" "${m#*:}" systemctl --user "$@"
    fi
}
