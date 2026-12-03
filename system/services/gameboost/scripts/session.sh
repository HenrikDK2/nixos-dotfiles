# shellcheck shell=bash
# Sourced by start.sh, exit.sh and notify.sh for D-Bus calls into the desktop
# user's session.

# as_user UID GID CMD...: run CMD as the user, on their session bus.
as_user() {
    local uid=$1 gid=$2
    shift 2
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" DISPLAY=:0 \
        setpriv --reuid="$uid" --regid="$gid" --init-groups "$@"
}
