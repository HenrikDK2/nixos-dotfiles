{ config, lib, pkgs, utils, ... }:

let
  pmqos = config.latency.gamePmQos;

  # Detection patterns, checked at build time below.
  patterns = import ./patterns.nix { inherit lib; };
  flag = "/run/gameboost/running.flag";

  gameboost = pkgs.stdenv.mkDerivation {
    name = "gameboost";

    # Nix edits (patterns included) don't rebuild the package.
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [ ./src ./scripts ./tests ];
    };

    dontConfigure = true;

    # libsystemd for gameboost-hold, -pmqos and -inhibit; the rest link only libc.
    buildInputs = [ pkgs.systemd ];

    # Dynamic on purpose: shared libc keeps the daemon's PSS at ~220 KB vs ~810 KB static.
    buildPhase = ''
      runHook preBuild

      $CC -O2 -s -Wall src/gameboostd.c -o gameboostd
      $CC -O2 -s -Wall src/gameboost-hold.c -o gameboost-hold -lsystemd
      $CC -O2 -s -Wall src/gameboost-pmqos.c -o gameboost-pmqos -lsystemd
      $CC -O2 -s -Wall src/gameboost-inhibit.c -o gameboost-inhibit -lsystemd
      $CC -O2 -s -Wall src/gameboost-pageout.c -o gameboost-pageout
      $CC -O2 -s -Wall src/gameboost-tree.c -o gameboost-tree

      runHook postBuild
    '';

    # A shell or C regression fails the build, not the restore at game end.
    doCheck = true;
    nativeCheckInputs = [ pkgs.shellcheck ];
    checkPhase = ''
      runHook preCheck

      shellcheck -x -P scripts scripts/start.sh scripts/exit.sh \
        scripts/adapt.sh scripts/restore.sh scripts/notify.sh \
        scripts/session.sh scripts/gpu.sh scripts/steam.sh
      # Warnings are shown, not fatal: the release flags stay -Wall.
      $CC -fsyntax-only -Wall -Wextra -Wformat=2 src/*.c
      bash tests/gpu-parse.sh scripts/gpu.sh tests
      bash tests/records.sh scripts

      runHook postCheck
    '';

    installPhase = ''
      runHook preInstall

      install -d "$out/libexec/gameboost"

      install -m755 gameboostd gameboost-hold gameboost-pmqos gameboost-inhibit \
        gameboost-pageout gameboost-tree \
        scripts/start.sh scripts/adapt.sh scripts/exit.sh scripts/notify.sh \
        "$out/libexec/gameboost/"
      # Sourced by the hook scripts: not executables.
      install -m644 scripts/session.sh scripts/gpu.sh scripts/restore.sh scripts/steam.sh \
        "$out/libexec/gameboost/"

      runHook postInstall
    '';
  };

  daemon = "${gameboost}/libexec/gameboost/gameboostd";
  patternArgs = [
    "-m" patterns.game "-x" patterns.exclude "-X" patterns.reaperExclude
    "-I" (lib.concatMapStringsSep "," toString patterns.nonGameAppIds)
    "-e" (lib.concatStringsSep "," patterns.envMarkers)
    "-E" (lib.concatStringsSep "," patterns.envGameMarkers)
  ];

  # Fails the build if a pattern doesn't compile or changes tests/cmdlines.tsv results.
  patternsCheck = pkgs.runCommand "gameboost-patterns-check" { } ''
    export LC_ALL=C
    ${lib.escapeShellArgs ([ daemon "-n" ] ++ patternArgs)} ||
      { echo "gameboost: invalid detection patterns (patterns.nix)" >&2; exit 1; }
    ${lib.escapeShellArgs ([ daemon "-t" ] ++ patternArgs)} \
      < ${./tests/cmdlines.tsv} > log || { grep -v '^\(game\|excluded\|none\)	' log >&2; exit 1; }
    touch $out
  '';

  # Tools that would fight GameBoost over nice/governor/EPP; a missing option counts as off.
  conflicts = {
    "programs.gamemode.enable" = "renices games and sets the CPU governor";
    "services.ananicy.enable" = "renices processes by its own rules";
    "services.system76-scheduler.enable" = "renices processes and sets cgroup weights";
    "services.auto-cpufreq.enable" = "sets the CPU governor and EPP";
  };
  enabled = path: lib.attrByPath (lib.splitString "." path) false config == true;
in
{
  warnings = lib.mapAttrsToList
    (path: what: "GameBoost: ${path} is on; it ${what}, which GameBoost also does during games.")
    (lib.filterAttrs (path: _: enabled path) conflicts);

  system.checks = [ patternsCheck ];

  # Lets wineserver map Windows thread priorities to nice (TIME_CRITICAL -11, DXVK
  # shader workers +4) instead of GameBoost's blanket -11. Applies from next login.
  systemd.services."user@".serviceConfig.LimitNICE = "-11";

  # Shows game mode, the tracked game and what was changed.
  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "gameboost-status";
      runtimeInputs = with pkgs; [ coreutils systemd ];
      text = ''
        GPU_SH=${gameboost}/libexec/gameboost/gpu.sh
        STEAM_SH=${gameboost}/libexec/gameboost/steam.sh
      '' + builtins.readFile ./scripts/status.sh;
    })
  ];

  # Started/stopped by start.sh/exit.sh when power-profiles-daemon drives the CPU.
  systemd.services.gameboost-hold = {
    description = "GameBoost: hold the performance power profile during a game";
    partOf = [ "gameboost.service" ];
    after = [ "power-profiles-daemon.service" ];

    serviceConfig = {
      Type = "notify";
      ExecStart = "${gameboost}/libexec/gameboost/gameboost-hold";
      TimeoutStartSec = "5s";
      # 3: PPD dropped the hold (manual change, powerdevil, restart); not retaken.
      SuccessExitStatus = "3";

      # Root only so polkit allows the hold without a session.
      CapabilityBoundingSet = "";
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      MemoryDenyWriteExecute = true;
      SystemCallArchitectures = "native";
    };
  };

  # See latency.gamePmQos. The kernel drops the limit if the helper dies.
  systemd.services.gameboost-pmqos = lib.mkIf pmqos.enable {
    description = "GameBoost: limit CPU wake-up latency during a game";
    partOf = [ "gameboost.service" ];

    serviceConfig = {
      Type = "notify";
      ExecStart =
        "${gameboost}/libexec/gameboost/gameboost-pmqos ${toString pmqos.maxLatencyUs}";
      TimeoutStartSec = "5s";

      # Root only to open /dev/cpu_dma_latency.
      CapabilityBoundingSet = "";
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateNetwork = true;
      DevicePolicy = "closed";
      DeviceAllow = [ "/dev/cpu_dma_latency w" ];
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      MemoryDenyWriteExecute = true;
      SystemCallArchitectures = "native";
    };
  };

  # Keeps the game user's desktop from dimming, locking or idle-suspending.
  systemd.services."gameboost-inhibit@" = {
    description = "GameBoost: keep the desktop of user %i awake during a game";
    partOf = [ "gameboost.service" ];
    environment.DBUS_SESSION_BUS_ADDRESS = "unix:path=/run/user/%i/bus";
    serviceConfig = {
      Type = "notify";
      ExecStart = "${gameboost}/libexec/gameboost/gameboost-inhibit";
      TimeoutStartSec = "5s";
      User = "%i";

      CapabilityBoundingSet = "";
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      PrivateNetwork = true;
      ProtectSystem = "strict";
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      MemoryDenyWriteExecute = true;
      SystemCallArchitectures = "native";
    };
  };

  # Starting the game target stops the idle target and every unit PartOf it;
  # exit.sh starts the idle target again.
  systemd.targets.gameboost-game = {
    description = "GameBoost: a game is running";
    conflicts = [ "gameboost-idle.target" ];
    # Not tied to gameboost.service: a restart mid-game keeps game mode.
  };
  # Not wanted by multi-user.target (nor are units below): a switch would restart
  # it and end game mode mid-game. Started by gameboost.service and exit.sh.
  systemd.targets.gameboost-idle = {
    description = "GameBoost: no game running";
    conflicts = [ "gameboost-game.target" ];
  };
  # Printing waits for the game to end; cups.path restarts cupsd afterwards for pending jobs.
  systemd.sockets.cups = lib.mkIf config.services.printing.enable {
    partOf = [ "gameboost-idle.target" ];
    wantedBy = lib.mkForce [ "gameboost-idle.target" ];
  };
  systemd.paths.cups = lib.mkIf config.services.printing.enable {
    partOf = [ "gameboost-idle.target" ];
    wantedBy = [ "gameboost-idle.target" ];
  };
  systemd.services.cups = lib.mkIf config.services.printing.enable {
    partOf = [ "gameboost-idle.target" ];
  };

  # Own slice so start.sh can demote builds during play.
  systemd.slices.builds.description = "Nix builds";
  systemd.services.nix-daemon.serviceConfig.Slice = "builds.slice";

  # GPU, CPU and storage settings may not survive a suspend.
  systemd.services.gameboost-resume = {
    description = "GameBoost: apply the game settings again after a suspend";
    wantedBy = [ "suspend.target" "hibernate.target" "hybrid-sleep.target" "suspend-then-hibernate.target" ];
    after = [ "suspend.target" "hibernate.target" "hybrid-sleep.target" "suspend-then-hibernate.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecCondition = "${pkgs.coreutils}/bin/test -e ${flag}";
      ExecStart = "${pkgs.systemd}/bin/systemctl kill --kill-whom=main -s SIGUSR1 gameboost.service";
    };
  };

  # Charger change mid-game: adapt.sh applies or drops AC-only settings. RUN, not SYSTEMD_WANTS
  # (only acts when a device appears). No start limit: USB-C sends event bursts.
  services.udev.extraRules = ''
    SUBSYSTEM=="power_supply", ATTR{type}=="Mains", ACTION=="change", RUN+="${pkgs.systemd}/bin/systemctl --no-block start gameboost-ac.service"
  '';
  systemd.services.gameboost-ac = {
    description = "GameBoost: adapt the game settings to a power source change";
    startLimitIntervalSec = 0;
    serviceConfig = {
      Type = "oneshot";
      ExecCondition = "${pkgs.coreutils}/bin/test -e ${flag}";
      ExecStart = "${pkgs.systemd}/bin/systemctl kill --kill-whom=main -s SIGUSR2 gameboost.service";
    };
  };

  systemd.services.gameboost = {
    description = "GameBoost game performance monitor";

    wantedBy = [ "graphical.target" ];

    after = [
      "graphical.target"
    ];

    # For the hook scripts only.
    path = with pkgs; [
      bash
      coreutils   # id
      procps      # pgrep
      psmisc      # killall
      systemd     # loginctl
      util-linux  # renice, ionice, setpriv
      libnotify   # notify-send
    ];

    environment.GAMEBOOST_PMQOS = if pmqos.enable then "1" else "0";
    environment.GAMEBOOST_DESKTOP = config.dotfiles.desktop;
    # Patterns are byte-wise and the hooks expect C collation.
    environment.LC_ALL = "C";

    serviceConfig = {
      Type = "simple";

      # Escapes the "\", "$" and "%" systemd would expand in patterns.
      ExecStart = utils.escapeSystemdExecArgs ([ daemon ] ++ patternArgs ++ [
        "-d" "${gameboost}/libexec/gameboost"
        "-f" flag
      ]);

      # Covers a crash, SIGKILL or exit.sh timeout; a no-op if nothing is left to restore.
      # -R resets the unit's idle priority.
      ExecStopPost = "-${daemon} -R ${gameboost}/libexec/gameboost/exit.sh";
      ExecStartPre = "-${pkgs.systemd}/bin/systemctl start --no-block gameboost-idle.target";

      # exit.sh's 8 s deadline plus SIGTERM/SIGKILL escalation.
      TimeoutStopSec = "15s";

      Restart = "on-failure";
      RestartSec = "2s";

      # Holds the game-mode flag and exit.sh's records; preserved so a restarted
      # daemon can restore what a killed one changed.
      RuntimeDirectory = "gameboost";
      RuntimeDirectoryPreserve = "yes";

      # Hooks get normal priority back. No CPUWeight=/IOWeight=: it would throttle
      # the hooks too (~1% of system.slice during a build).
      Nice = 19;
      CPUSchedulingPolicy = "idle";
      IOSchedulingClass = "idle";
      IOSchedulingPriority = 7;

      # No CPUAccounting=: always on, and systemd 258 warns about it.
      MemoryAccounting = true;
    };
  };
}
