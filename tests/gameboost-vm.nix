# NixOS VM test for GameBoost: a fake game is detected, the session-wide
# changes are made and undone, and a killed daemon restores and recovers.
#
#   nix build .#checks.x86_64-linux.gameboost -L
#
# Standalone: only the gameboost module and stubs for the two options it
# reads, so the test doesn't depend on this machine's hardware config. The VM
# has no cpufreq, amdgpu or NVMe; those paths are not covered here.
{ pkgs }:

let
  # A program whose command line matches "/Games/.+\.x86_64": the coreutils
  # tools are one multi-call binary, so a copy of `sleep` wouldn't run.
  # "Fake.x86_64 SECONDS AFTER" also starts a helper ("sleep 6001") AFTER
  # seconds in, as games start shader compilers and crash handlers.
  fakeGame = pkgs.runCommandCC "fake-game" { } ''
    mkdir -p "$out/Games/Fake"
    cat > game.c <<'EOF'
    #include <stdlib.h>
    #include <sys/resource.h>
    #include <sys/syscall.h>
    #include <unistd.h>
    int main(int c, char **v) {
      if (c > 2) {
        sleep(atoi(v[2]));
        if (fork() == 0) {
          /* Back to the default priority the game's boost would pass on:
           * only gameboostd can boost the helper again. */
          setpriority(PRIO_PROCESS, 0, 0);
          syscall(SYS_ioprio_set, 1, 0, 0);
          execl("${pkgs.coreutils}/bin/sleep", "sleep", "6001", (char *)0);
          _exit(1);
        }
      }
      sleep(c > 1 ? atoi(v[1]) : 600);
      return 0;
    }
    EOF
    $CC -O2 game.c -o "$out/Games/Fake/Fake.x86_64"
    # Sleeps for its last argument: a stand-in for Steam's reaper
    # ("reaper SteamLaunch AppId=N -- TARGET..."), and for programs run with
    # a launcher's environment marker.
    mkdir -p "$out/Steam/ubuntu12_32"
    printf '#include <stdlib.h>\n#include <unistd.h>\nint main(int c, char **v) { sleep(atoi(v[c - 1])); return 0; }\n' > reaper.c
    $CC -O2 reaper.c -o "$out/Steam/ubuntu12_32/reaper"
  '';
in
pkgs.testers.runNixOSTest {
  name = "gameboost";

  nodes.machine = { lib, ... }: {
    imports = [ ../modules/services/gameboost ];

    options = {
      dotfiles.desktop = lib.mkOption { type = lib.types.str; default = "none"; };
      latency.gamePmQos = {
        enable = lib.mkOption { type = lib.types.bool; default = false; };
        maxLatencyUs = lib.mkOption { type = lib.types.int; default = 0; };
      };
    };

    config = {
      # gameboost.service is wanted by graphical.target, as on the desktop.
      systemd.defaultUnit = "graphical.target";

      users.users.alice = { isNormalUser = true; uid = 1000; linger = true; };

      # Stopped for the game and started again after it.
      services.printing.enable = true;

      # Frozen for the game and thawed after it.
      systemd.slices.background = { };
      systemd.services.background-work = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.Slice = "background.slice";
        script = "while :; do sleep 1; done";
      };

      environment.systemPackages = [ fakeGame pkgs.procps ];
    };
  };

  testScript = { nodes, ... }: ''
    import time

    game = "${fakeGame}/Games/Fake/Fake.x86_64"
    reaper = "${fakeGame}/Steam/ubuntu12_32/reaper"
    exit_sh = "${nodes.machine.systemd.services.gameboost.serviceConfig.ExecStopPost}".split(" -R ")[1]
    runs = [0]

    def run_game(extra=""):
        runs[0] += 1
        machine.succeed(
            "su alice -c 'XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --scope "
            f"-u fakegame{runs[0]} {game} 600{extra}' >/dev/null 2>&1 &"
        )

    def game_pid():
        return machine.succeed(f"pgrep -xf '{game} 600( [0-9]+)?'").split()[0]

    def journal_count(text):
        return int(machine.succeed(f"journalctl -u gameboost -o cat | grep -c '{text}' || true").strip())

    def wait_more(text, n, timeout=60):
        machine.wait_until_succeeds(
            f"test $(journalctl -u gameboost -o cat | grep -c '{text}') -gt {n}", timeout=timeout
        )

    def wait_game_mode():
        machine.wait_until_succeeds("test -f /run/gameboost/running.flag", timeout=120)
        machine.wait_until_fails("systemctl is-active cups.socket", timeout=120)
        machine.wait_until_succeeds(
            "systemctl show -p FreezerState --value background.slice | grep -qx frozen",
            timeout=120,
        )
        machine.wait_until_succeeds("test -e /run/gameboost/state", timeout=120)

    def wait_normal_mode():
        machine.wait_until_fails("test -f /run/gameboost/running.flag", timeout=120)
        machine.wait_until_succeeds("systemctl is-active cups.socket", timeout=120)
        machine.wait_until_succeeds(
            "systemctl show -p FreezerState --value background.slice | grep -qx running",
            timeout=120,
        )
        machine.wait_until_fails("test -e /run/gameboost/state", timeout=120)
        # start.sh and the jobs it left in the background went with game mode.
        # "[l]" keeps the pattern from matching the shell running pgrep.
        try:
            machine.wait_until_fails("pgrep -f '[l]ibexec/gameboost/start[.]sh'", timeout=30)
        except Exception:
            print(machine.succeed("pgrep -af '[l]ibexec/gameboost/start[.]sh' || true"))
            raise

    def hold_desktop_lock(seconds):
        # A desktop record makes exit.sh wait for the lock in restore_desktop.
        # Detached from the command's output, which the driver waits for.
        machine.succeed(
            "printf '1000 100\\n' > /run/gameboost/desktop; "
            f"(flock /run/gameboost/desktop.lock sleep {seconds} </dev/null >/dev/null 2>&1 &) ; sleep 0.5"
        )

    machine.wait_for_unit("multi-user.target")
    # Drivers still binding (slow without KVM) set power/control back to
    # auto mid-game, which exit.sh then rightly leaves alone ("left 1").
    machine.succeed("udevadm settle --timeout=600")
    machine.wait_for_unit("gameboost.service")
    machine.wait_for_unit("user@1000.service")
    machine.wait_for_unit("background-work.service")
    machine.wait_until_succeeds("journalctl -u gameboost | grep -q 'Watching exec events'")
    # gameboost.service starts the idle target (ExecStartPre, --no-block).
    machine.wait_until_succeeds("systemctl is-active gameboost-idle.target")
    machine.wait_until_succeeds("systemctl is-active cups.socket")
    # A background app that gets only the CPU time the game leaves free.
    machine.succeed(
        "su alice -c 'XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --scope "
        "-u app-thunderbird-test sleep 6002' >/dev/null 2>&1 &"
    )
    tb = "/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/app.slice/app-thunderbird-test.scope"
    machine.wait_until_succeeds(f"test -d {tb}")
    nix_weight = "/run/systemd/system.control/builds.slice.d/50-CPUWeight.conf"
    machine.succeed("test \"$(systemctl show -p Slice --value nix-daemon.service)\" = builds.slice")

    with subtest("a game is detected and boosted"):
        run_game()
        wait_game_mode()
        pid = game_pid()
        # The game itself is tracked, not a wrapper that has its path in argv.
        machine.wait_until_succeeds(f"grep -qx 'pid={pid}' /run/gameboost/running.flag")
        machine.wait_until_succeeds(f"test \"$(ps -o ni= -p {pid} | tr -d ' ')\" = -11", timeout=60)
        # The game runs in a scope of its own, whose CPUWeight=1000 also
        # makes systemd enable the cpu controller for it.
        machine.wait_until_succeeds(
            f"grep -q '/app[.]slice/gameboost-game-{pid}[.]scope$' /proc/{pid}/cgroup", timeout=60
        )
        cg = machine.succeed(f"sed -n 's/^0:://p' /proc/{pid}/cgroup").strip()
        machine.wait_until_succeeds(f"grep -qx 1000 /sys/fs/cgroup{cg}/cpu.weight")
        machine.fail("journalctl -u gameboost -o cat | grep -q 'could not move the game'")
        # Started from root's 0 here; a desktop's 100 or 200 goes down as much.
        machine.succeed(f"grep -qx -- -99 /proc/{pid}/oom_score_adj")
        # Game mode's targets, nix-daemon's builds and the background app.
        machine.wait_until_succeeds("systemctl is-active gameboost-game.target")
        machine.fail("systemctl is-active gameboost-idle.target")
        # nixos-rebuild switch starts the active targets again: that pulls
        # neither the idle target nor CUPS back in mid-game.
        machine.succeed("systemctl start multi-user.target sockets.target graphical.target")
        machine.succeed("systemctl is-active gameboost-game.target")
        machine.fail("systemctl is-active gameboost-idle.target")
        machine.fail("systemctl is-active cups.socket")
        machine.wait_until_succeeds(f"grep -qx 'CPUWeight=idle' {nix_weight}")
        machine.wait_until_succeeds(f"grep -qx 1 {tb}/cpu.idle")
        # The idle inhibitor ran as alice on her bus; the VM has no desktop
        # to inhibit, which ends the service cleanly.
        machine.wait_until_succeeds(
            "journalctl -u gameboost-inhibit@1000 -o cat | grep -Eq 'Cannot inhibit screen saver|No session bus'"
        )
        machine.wait_until_succeeds("test \"$(systemctl show -p Result --value gameboost-inhibit@1000)\" = success")
        machine.wait_until_succeeds("journalctl -u gameboost -o cat | grep -q 'applied [0-9]*, failed 0'")
        # Records are "FILE<TAB>ORIGINAL<TAB>APPLIED".
        machine.succeed("awk -F'\\t' 'NF != 3 { exit 1 }' /run/gameboost/state")
        machine.succeed("cp /run/gameboost/state /tmp/state.bak")

    with subtest("a resume signal re-applies and doesn't stop the daemon"):
        main_pid = machine.succeed("systemctl show -p MainPID --value gameboost").strip()
        applied = journal_count("applied [0-9]*, failed 0")
        machine.succeed("systemctl start gameboost-resume.service")
        machine.wait_until_succeeds("journalctl -u gameboost -o cat | grep -q 'Back from suspend'")
        # adapt.sh resume ran and applied the settings again.
        wait_more("applied [0-9]*, failed 0", applied)
        machine.fail("journalctl -u gameboost -o cat | grep -E 'adapt[.]sh (exited|killed)'")
        machine.succeed("systemctl kill -s HUP --kill-whom=main gameboost")
        machine.wait_until_succeeds("journalctl -u gameboost -o cat | grep -q 'SIGHUP ignored'")
        time.sleep(1)
        assert main_pid == machine.succeed("systemctl show -p MainPID --value gameboost").strip()

    with subtest("a power source change is adapted to"):
        machine.succeed("systemctl start gameboost-ac.service")
        machine.wait_until_succeeds(
            "journalctl -u gameboost -o cat | grep -q 'Power source changed'", timeout=60
        )
        # No battery in the VM: on AC, so the settings are applied again.
        machine.wait_until_succeeds(
            "journalctl -u gameboost -o cat | grep -q 'on AC power'", timeout=60
        )
        # Real uevents from a mains supply, more than once: udev starts
        # gameboost-ac on every change, not only the first after boot.
        # test_power also adds a battery, which makes the VM a laptop.
        machine.succeed("modprobe test_power")
        machine.succeed("udevadm settle")
        for online, text, n in [("off", "on battery", 0), ("on", "on AC power", 1), ("off", "on battery", 1), ("on", "on AC power", 2)]:
            machine.succeed(f"echo {online} > /sys/module/test_power/parameters/ac_online")
            wait_more(text, n)
        # A desktop again; the AC settings (storage included) come back.
        applied = journal_count("applied [0-9]*, failed 0")
        machine.succeed("rmmod test_power")
        machine.succeed("systemctl start gameboost-ac.service")
        wait_more("on AC power", 3)
        wait_more("applied [0-9]*, failed 0", applied)

    with subtest("game mode lasts through a short gap"):
        exits = journal_count("Leaving game mode")
        machine.succeed(f"kill {pid}")
        wait_more("No game running", 0)
        time.sleep(2)
        run_game()
        machine.wait_until_succeeds(
            "journalctl -u gameboost -o cat | grep -q 'Game back within the grace period'", timeout=60
        )
        machine.succeed("test -f /run/gameboost/running.flag")
        assert journal_count("Leaving game mode") == exits, "exit.sh ran during the grace period"
        pid = game_pid()
        machine.wait_until_succeeds(f"grep -qx 'pid={pid}' /run/gameboost/running.flag")
        machine.wait_until_succeeds(f"test \"$(ps -o ni= -p {pid} | tr -d ' ')\" = -11", timeout=60)

    with subtest("a process the game starts later is boosted by the daemon"):
        gaps = journal_count("No game running")
        machine.succeed(f"kill {pid}")
        wait_more("No game running", gaps)
        run_game(" 5")
        machine.wait_until_succeeds("pgrep -xf 'sleep 6001'", timeout=60)
        helper = machine.succeed("pgrep -xf 'sleep 6001'").split()[0]
        machine.wait_until_succeeds(f"test \"$(ps -o ni= -p {helper} | tr -d ' ')\" = -11", timeout=30)
        machine.wait_until_succeeds(
            "journalctl -u gameboost -o cat | grep -q 'Boosted a new game process.*comm=sleep'", timeout=30
        )
        pid = game_pid()
        machine.wait_until_succeeds(f"grep -qx 'pid={pid}' /run/gameboost/running.flag")
        cgroup = lambda p: f"sed -n 's/^0:://p' /proc/{p}/cgroup"
        machine.wait_until_succeeds(f"{cgroup(pid)} | grep -q '/gameboost-game-[0-9]*[.]scope$'", timeout=60)
        # Another game process, started outside the game's scope, joins it
        # (adapt.sh cg:PID): the scope accepts processes later on.
        run_game(" 590")   # no helper: sleeps 590 s first
        machine.wait_until_succeeds(f"pgrep -xf '{game} 600 590'", timeout=60)
        other = machine.succeed(f"pgrep -xf '{game} 600 590'").split()[0]
        machine.wait_until_succeeds(f"test \"$({cgroup(other)})\" = \"$({cgroup(pid)})\"", timeout=60)
        machine.fail("journalctl -u gameboost -o cat | grep -q 'could not move the game'")
        # No hook failed during play (adapt.sh runs included).
        machine.fail("journalctl -u gameboost -o cat | grep -E '(start|adapt)[.]sh (exited|killed)'")

    with subtest("everything is undone when the game exits"):
        machine.succeed("pkill -xf 'sleep 6001'")
        machine.succeed(f"kill {pid} {other}")
        wait_normal_mode()
        machine.wait_until_succeeds("journalctl -u gameboost -o cat | grep -q 'restored [0-9]*, left 0, failed 0'")
        # The unit properties are back to their defaults, the targets swapped.
        # set-property's runtime drop-in is gone too: it would pin the value.
        machine.fail(f"test -e {nix_weight}")
        machine.succeed(f"test ! -e {tb}/cpu.idle || grep -qx 0 {tb}/cpu.idle")
        machine.fail("test -e /run/gameboost/units")
        machine.succeed("systemctl is-active gameboost-idle.target")
        machine.fail("systemctl is-active gameboost-game.target")

    with subtest("exit.sh again with the same records changes nothing"):
        machine.succeed("cp /tmp/state.bak /run/gameboost/state")
        out = machine.succeed(f"{exit_sh}")
        assert "restored 0, left 0, failed 0" in out, out
        machine.fail("test -e /run/gameboost/state")
        machine.succeed(f"{exit_sh}")   # nothing left: returns at once

    with subtest("a game started while exit.sh runs is entered after it"):
        run_game()
        wait_game_mode()
        pid = game_pid()
        gaps, exits = journal_count("No game running"), journal_count("Leaving game mode")
        machine.succeed(f"kill {pid}")
        wait_more("No game running", gaps)
        # Held past the grace period, into exit.sh's restore_desktop.
        hold_desktop_lock(13)
        wait_more("Leaving game mode", exits)
        # exit.sh removed the flag and now waits for the desktop lock.
        machine.wait_until_fails("test -f /run/gameboost/running.flag", timeout=60)
        detected = journal_count("Detected game process")
        run_game()
        wait_more("Detected game process", detected, timeout=60)
        journal = machine.succeed("journalctl -u gameboost -o cat")
        last = journal[journal.rindex("Leaving game mode"):]
        # Entered only once exit.sh was done.
        assert last.index("Back in normal mode") < last.index("Detected game process"), last
        wait_game_mode()
        machine.fail("test -e /run/gameboost/desktop")

    with subtest("a crash while exit.sh runs is finished after the restart"):
        pid = game_pid()
        gaps, exits = journal_count("No game running"), journal_count("Leaving game mode")
        machine.succeed(f"kill {pid}")
        wait_more("No game running", gaps)
        hold_desktop_lock(14)
        wait_more("Leaving game mode", exits)
        time.sleep(1)
        machine.succeed("systemctl kill -s KILL --kill-whom=main gameboost.service")
        wait_normal_mode()
        machine.wait_until_fails("test -e /run/gameboost/desktop", timeout=60)
        machine.wait_for_unit("gameboost.service")

    with subtest("a killed daemon restores, restarts and finds the game again"):
        detected = journal_count("Detected game process")
        run_game()
        wait_game_mode()
        machine.succeed("systemctl kill -s KILL gameboost.service")
        # ExecStopPost runs exit.sh, Restart= brings the daemon back, and its
        # startup scan enters game mode again for the game still running.
        machine.wait_until_succeeds(
            f"test $(journalctl -u gameboost -o cat | grep -c 'Detected game process') -ge {detected + 2}",
            timeout=120,
        )
        wait_game_mode()
        pid = game_pid()
        machine.wait_until_succeeds(f"grep -qx 'pid={pid}' /run/gameboost/running.flag")

    with subtest("stopping during a game is bounded"):
        # exit.sh waits for the desktop lock (bounded), and ExecStopPost
        # doesn't run it again after a clean stop.
        hold_desktop_lock(60)
        start = time.monotonic()
        machine.succeed("systemctl stop gameboost.service")
        took = time.monotonic() - start
        assert took < 15, f"stop took {took:.1f} s"
        machine.succeed("systemctl is-active cups.socket")
        machine.fail("test -e /run/gameboost/running.flag")
        machine.succeed(f"kill {game_pid()}")
        machine.wait_until_fails(f"pgrep -xf '{game} 600'", timeout=30)
        machine.succeed("pkill -f '[f]lock /run/gameboost/desktop[.]lock' || true")

    with subtest("settings left by an earlier run are restored at start"):
        machine.succeed(
            "rm -f /run/gameboost/desktop; echo applied > /tmp/gb-recovery; "
            "printf '/tmp/gb-recovery\\toriginal\\tapplied\\n' > /run/gameboost/state"
        )
        machine.succeed("systemctl start gameboost.service")
        machine.wait_until_succeeds(
            "journalctl -u gameboost -o cat | grep -q 'Restoring settings left by an earlier run'"
        )
        machine.wait_until_fails("test -e /run/gameboost/state", timeout=60)
        machine.succeed("grep -qx original /tmp/gb-recovery")

    with subtest("the flag names the Steam game"):
        machine.succeed(
            f"su alice -c '{reaper} SteamLaunch AppId=570 -- Z:/Games/Dota/dota2.exe 600' >/dev/null 2>&1 &"
        )
        wait_game_mode()
        machine.succeed("grep -qx appid=570 /run/gameboost/running.flag")
        machine.succeed("grep -qx exe=dota2.exe /run/gameboost/running.flag")
        machine.succeed("pkill -f 'AppId=57[0] '")
        wait_normal_mode()

    with subtest("a Steam app that is not a game doesn't start game mode"):
        detected = journal_count("Detected game process")
        machine.succeed(
            f"su alice -c '{reaper} SteamLaunch AppId=431960 -- Z:/Steam/wallpaper_engine/launcher.exe 600' >/dev/null 2>&1 &"
        )
        machine.wait_until_succeeds("pgrep -f 'AppId=43196[0] '")
        time.sleep(5)
        assert journal_count("Detected game process") == detected, "Wallpaper Engine started game mode"
        machine.fail("test -f /run/gameboost/running.flag")
        machine.succeed("pkill -f 'AppId=43196[0] '")

    with subtest("a game known only by its launcher's environment marker is detected"):
        # Outside the store, as a Lutris or Heroic game is.
        machine.succeed(f"cp {reaper} /tmp/tool")
        machine.succeed("su alice -c 'LUTRIS_GAME_UUID=test /tmp/tool 600' >/dev/null 2>&1 &")
        wait_game_mode()
        machine.succeed("grep -qx exe=tool /run/gameboost/running.flag")
        out = machine.succeed("gameboost-status")
        assert "GameBoost: game mode" in out and "game:     tool" in out, out
        machine.succeed("pkill -xf '/tmp/tool 600'")
        wait_normal_mode()

    with subtest("the end of game mode is summed up and can be verified"):
        machine.wait_until_succeeds(
            "journalctl -u gameboost -o cat | grep -q 'gameboost: game mode: [0-9]* min'"
        )
        out = machine.succeed("gameboost-status --verify")
        assert "everything is as the last restore left it" in out, out
        # A value changed after the restore is reported.
        machine.succeed(
            "echo restored > /tmp/gb-verify; "
            "printf '/tmp/gb-verify\\trestored\\tapplied\\n' > /run/gameboost/state.last"
        )
        machine.succeed("gameboost-status --verify")
        machine.succeed("echo changed > /tmp/gb-verify")
        out = machine.fail("gameboost-status --verify")
        assert "restored -> changed" in out, out

    with subtest("the daemon stays small and quiet while idle"):
        # Stopping timers.target leaves its timers running: the units themselves.
        machine.succeed("systemctl stop background-work.service '*.timer'")
        main_pid = machine.succeed("systemctl show -p MainPID --value gameboost").strip()

        def switches():
            return int(machine.succeed(f"awk '/^voluntary_ctxt_switches/ {{ print $2 }}' /proc/{main_pid}/status"))

        time.sleep(5)
        # Each driver command execs a few processes: one batch per probe.
        before = switches()
        time.sleep(30)
        idle = switches() - before
        # Its own memory (heap, stack, data): Pss also counts a share of
        # glibc's code, which depends on how many processes map glibc (few
        # in this VM, hundreds on a desktop). About 100 KB of it are static
        # tables (the proc and cgroup caches), 40 KB stack, and the heap
        # holds the compiled patterns, which glibc's regex makes large: a
        # game's first match compiles each alternative it tries.
        def memory():
            return dict(
                line.split()[:2] for line in
                machine.succeed(f"grep -E '^(Rss|Pss|Pss_Anon|Pss_File):' /proc/{main_pid}/smaps_rollup").splitlines()
            )
        mem = memory()
        anon = int(mem["Pss_Anon:"])
        fds = int(machine.succeed(f"ls /proc/{main_pid}/fd | wc -l"))
        procs = machine.succeed("cat /sys/fs/cgroup/system.slice/gameboost.service/cgroup.procs").split()
        comms = sorted(machine.succeed(f"cat /proc/{p}/comm 2>/dev/null || true").strip() for p in procs)
        print(
            f"idle: {idle} wake-ups in 30 s, Rss {mem['Rss:']} KB, Pss {mem['Pss:']} KB "
            f"(own {anon} KB, files {mem['Pss_File:']} KB), {fds} fds, processes {comms}"
        )
        assert idle <= 6, f"{idle} wake-ups in 30 s while idle"
        assert anon <= 1024, f"{anon} KB of its own memory"
        assert fds <= 8, f"{fds} open fds"
        assert comms == ["gameboostd"], f"processes left in gameboost.service: {comms}"

        # Exec noise wakes it about once per batch, and it is quiet again
        # right after.
        before = switches()
        t0 = time.time()
        machine.succeed("for i in $(seq 300); do /run/current-system/sw/bin/true; done")
        took = time.time() - t0
        noisy = switches() - before
        time.sleep(3)
        before = switches()
        time.sleep(5)
        after = switches() - before
        print(f"exec noise: {noisy} wake-ups over {took:.1f} s, {after} in 5 s after it")
        assert noisy <= 2 * took + 10, f"{noisy} wake-ups for 300 execs over {took:.1f} s"
        assert after <= 3, f"{after} wake-ups after the exec noise"

        # Another game changes nothing lasting: no leak per game.
        run_game()
        wait_game_mode()
        machine.succeed(f"kill {game_pid()}")
        wait_normal_mode()
        time.sleep(2)
        grown = int(memory()["Pss_Anon:"]) - anon
        print(f"own memory after another game: {grown:+d} KB")
        assert grown <= 64, f"{grown} KB more of its own memory after a game"
  '';
}
