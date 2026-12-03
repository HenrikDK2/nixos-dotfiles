#!/bin/bash

# adapt.sh VERB... [cg:PID...] -- ROOTPID...: changes during the game, run
# by gameboostd one at a time (never alongside start.sh or exit.sh), with the
# game's root processes after "--". Every change goes through start.sh's
# set_saved, so exit.sh restores it like the rest.
#
#   render    pick the render thread again (boost_render_thread)
#   pageout   page out Steam's web helper (pageout_steam_helper)
#   tree      boost ROOTPIDs and their descendants (a new game took over)
#   scope     move game processes started since into the game's scope
#   cg:PID    a game process started in a cgroup of its own (gameboostd
#             boosted the process itself): into the game's scope, else
#             raise its cgroup's cpu.weight
#   demote    deprioritize background apps started during the game
#   reclaim   reclaim memory from other apps (the game stalls on memory);
#             exit status 3 when there was too little to reclaim
#   resume    after a suspend: apply the system settings again
#   ac        AC plugged in or pulled during the game

# shellcheck source=start.sh
. "${BASH_SOURCE[0]%/*}/start.sh"

# The CPU and GPU part of apply_system, which follows AC: storage is left
# alone on laptops, and the per-process boost doesn't depend on power.
POWER_FILES='@(*cpufreq*|*intel_pstate*|*amd_x3d_mode*|*pp_power_profile_mode*|*power_dpm_force_performance_level*|/sys/bus/pci/devices/*/power/control|*pcie_aspm*)'

# adapt_ac: on AC, the full apply_system; on battery, back to the settings
# from before the game for the power part, records kept for the next plug-in.
adapt_ac() {
    if on_ac; then
        echo "gameboost: on AC power: applying the performance settings"
        apply_system
    else
        echo "gameboost: on battery: power settings back to normal"
        systemctl stop --no-block gameboost-hold.service gameboost-pmqos.service 2>/dev/null
        # restore_state, loaded only here (once): the other verbs don't
        # need it.
        # shellcheck source=restore.sh
        declare -F restore_state >/dev/null || . "${BASH_SOURCE[0]%/*}/restore.sh"
        restore_state "$POWER_FILES"
        echo "gameboost: restored $RESTORED, left $LEFT, failed $FAILED"
    fi
}

main() {
    local verbs=() cgpids=() v p status=0
    while (($#)) && [[ $1 != -- ]]; do
        case $1 in
            cg:*) cgpids+=("${1#cg:}") ;;
            *) verbs+=("$1") ;;
        esac
        shift
    done
    (($#)) && shift   # "--"
    ((${#cgpids[@]})) && verbs+=(cg)
    # The memory reclaim last: it runs at SCHED_IDLE and can be starved, and
    # the rest (an AC change, a cgroup boost) shouldn't wait for it.
    for v in "${!verbs[@]}"; do
        [[ ${verbs[v]} == reclaim ]] && { unset 'verbs[v]'; verbs+=(reclaim); }
    done

    [ -f "$FLAG" ] || return 0
    load_saved

    for v in "${verbs[@]}"; do
        [ -f "$FLAG" ] || break
        case $v in
            render) tree_pids "$@"; boost_render_thread "${TREE[@]}" ;;
            pageout)
                chrt -i -p 0 "$BASHPID" >/dev/null 2>&1
                pageout_steam_helper
                chrt -o -p 0 "$BASHPID" >/dev/null 2>&1 ;;
            tree) boost_tree "$@" ;;
            scope)
                tree_pids "$@"
                game_scope "$1" "${TREE[@]}" ||
                    for p in "${TREE[@]}"; do boost_cgroup "$p"; done ;;
            cg)
                game_scope "$1" "${cgpids[@]}"
                for p in "${cgpids[@]}"; do boost_cgroup "$p"; done ;;
            demote) mark_game_cgroups "$@"; deprioritize_background ;;
            reclaim)
                # Left at SCHED_IDLE afterwards: the reclaim runs last (see
                # above), and the summary needs no normal priority.
                mark_game_cgroups "$@"
                chrt -i -p 0 "$BASHPID" >/dev/null 2>&1
                reclaim_idle_apps || status=3 ;;
            resume) apply_system ;;
            ac) adapt_ac ;;
            *) echo "<4>gameboost: adapt.sh: unknown verb $v" >&2 ;;
        esac
    done
    ((N_APPLIED + N_FAILED)) && summary
    return "$status"
}

main "$@"
