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
  fakeGame = pkgs.runCommandCC "fake-game" { } ''
    mkdir -p "$out/Games/Fake"
    printf '#include <stdlib.h>\n#include <unistd.h>\nint main(int c, char **v) { sleep(c > 1 ? atoi(v[1]) : 600); return 0; }\n' > game.c
    $CC -O2 game.c -o "$out/Games/Fake/Fake.x86_64"
  '';
in
pkgs.testers.runNixOSTest {
  name = "gameboost";

  nodes.machine = { lib, ... }: {
    imports = [ ../modules/core/gameboost ];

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

  testScript = ''
    game = "${fakeGame}/Games/Fake/Fake.x86_64"
    run_game = (
        "su alice -c 'XDG_RUNTIME_DIR=/run/user/1000 systemd-run --user --scope "
        f"-u fakegame {game} 600' >/dev/null 2>&1 &"
    )

    def game_pid():
        return machine.succeed(f"pgrep -xf '{game} 600'").split()[0]

    def wait_game_mode():
        machine.wait_until_succeeds("test -f /run/gameboost/running.flag", timeout=120)
        machine.wait_until_fails("systemctl is-active cups.socket", timeout=120)
        machine.wait_until_succeeds(
            "systemctl show -p FreezerState --value background.slice | grep -qx frozen",
            timeout=120,
        )

    def wait_normal_mode():
        machine.wait_until_fails("test -f /run/gameboost/running.flag", timeout=120)
        machine.wait_until_succeeds("systemctl is-active cups.socket", timeout=120)
        machine.wait_until_succeeds(
            "systemctl show -p FreezerState --value background.slice | grep -qx running",
            timeout=120,
        )
        machine.wait_until_fails("test -e /run/gameboost/state", timeout=120)

    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("gameboost.service")
    machine.wait_for_unit("user@1000.service")
    machine.wait_for_unit("background-work.service")
    machine.wait_until_succeeds("journalctl -u gameboost | grep -q 'Watching exec events'")
    machine.succeed("systemctl is-active cups.socket")

    with subtest("a game is detected and boosted"):
        machine.succeed(run_game)
        wait_game_mode()
        pid = game_pid()
        # The game itself is tracked, not a wrapper that has its path in argv.
        machine.wait_until_succeeds(f"grep -qx 'pid={pid}' /run/gameboost/running.flag")
        machine.wait_until_succeeds(f"test \"$(ps -o ni= -p {pid} | tr -d ' ')\" = -11", timeout=60)
        # The weight boost needs the cpu controller in the game's cgroup.
        # systemd's user manager enables it only when some unit there asks
        # for CPU settings, which nothing does here: then start.sh says so.
        cg = machine.succeed(f"sed -n 's/^0:://p' /proc/{pid}/cgroup").strip()
        weight = f"/sys/fs/cgroup{cg}/cpu.weight"
        machine.wait_until_succeeds(
            f"if [ -e {weight} ]; then grep -qx 1000 {weight}; "
            "else journalctl -u gameboost -o cat | grep -q 'could not set cpu.weight'; fi",
            timeout=120,
        )

    with subtest("everything is undone when the game exits"):
        machine.succeed(f"kill {pid}")
        wait_normal_mode()

    with subtest("a killed daemon restores, restarts and finds the game again"):
        machine.succeed(run_game)
        wait_game_mode()
        machine.succeed("systemctl kill -s KILL gameboost.service")
        # ExecStopPost runs exit.sh, Restart= brings the daemon back, and its
        # startup scan enters game mode again for the game still running.
        machine.wait_until_succeeds(
            "test $(journalctl -u gameboost -o cat | grep -c 'Detected game process') -ge 3",
            timeout=120,
        )
        wait_game_mode()
        pid = game_pid()
        machine.wait_until_succeeds(f"grep -qx 'pid={pid}' /run/gameboost/running.flag")
        machine.succeed(f"kill {pid}")
        wait_normal_mode()
  '';
}
