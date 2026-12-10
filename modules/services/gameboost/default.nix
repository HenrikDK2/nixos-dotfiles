{ config, lib, pkgs, utils, ... }:

let
  pmqos = config.latency.gamePmQos;

  # Detection patterns: built-in data (patterns.nix), checked below.
  patterns = import ./patterns.nix { inherit lib; };
  flag = "/run/gameboost/running.flag";

  gameboost = pkgs.stdenv.mkDerivation {
    name = "gameboost";

    # Only the C sources, hook scripts and their tests: edits to the Nix
    # files (patterns included) don't rebuild the package.
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [ ./src ./scripts ./tests ];
    };

    dontConfigure = true;

    # libsystemd for gameboost-hold, -pmqos and -inhibit (sd-bus, sd_notify);
    # gameboostd, gameboost-pageout and gameboost-tree link just libc.
    buildInputs = [ pkgs.systemd ];

    # Dynamically linked on purpose: libc pages are shared with every other
    # process, so the daemon's real footprint (PSS) is ~220 KB versus ~810 KB
    # for a static build, whose private copy of libc code counts in full.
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

    # Static checks, so a shell or C regression fails `nixos-rebuild` instead
    # of the restore path at the end of a game.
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

  # A pattern that doesn't compile, or that changes what the corpus in
  # tests/cmdlines.tsv expects, fails the build rather than the service.
  patternsCheck = pkgs.runCommand "gameboost-patterns-check" { } ''
    export LC_ALL=C
    ${lib.escapeShellArgs ([ daemon "-n" ] ++ patternArgs)} ||
      { echo "gameboost: invalid detection patterns (patterns.nix)" >&2; exit 1; }
    ${lib.escapeShellArgs ([ daemon "-t" ] ++ patternArgs)} \
      < ${./tests/cmdlines.tsv} > log || { grep -v '^\(game\|excluded\|none\)	' log >&2; exit 1; }
    touch $out
  '';

  # Tools that also renice games or set the governor/EPP, and would fight
  # GameBoost over them. Looked up by path: an option missing from this
  # nixpkgs counts as off.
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

  # Let Wine/Proton set its own thread priorities. wineserver maps Windows
  # priorities to nice values only when RLIMIT_NICE allows it: with -11 a
  # normal thread runs at 0, a TIME_CRITICAL one at -11 and DXVK's
  # low-priority shader workers at +4, instead of everything at GameBoost's
  # blanket -11 (start.sh skips the renice for such processes). Applies to the
  # user's systemd manager, which starts Steam and other apps; sudo, ssh and
  # TTY logins keep the default. The session can already get nice -15 through
  # rtkit. Takes effect at the next login.
  systemd.services."user@".serviceConfig.LimitNICE = "-11";

  # `gameboost-status`: game mode, the tracked game, and what was changed.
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

  # Started by start.sh while a game runs (when power-profiles-daemon drives
  # the CPU) and stopped by exit.sh. PartOf: stopping or restarting GameBoost
  # also drops the hold.
  systemd.services.gameboost-hold = {
    description = "GameBoost: hold the performance power profile during a game";
    partOf = [ "gameboost.service" ];
    after = [ "power-profiles-daemon.service" ];

    serviceConfig = {
      Type = "notify";
      ExecStart = "${gameboost}/libexec/gameboost/gameboost-hold";
      TimeoutStartSec = "5s";
      # 3: PPD dropped the hold (profile changed by hand or by powerdevil,
      # or PPD restarted). Not held again, which could fight powerdevil.
      SuccessExitStatus = "3";

      # Root only so polkit allows the hold without a session; nothing else.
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

  # Started by start.sh while a game runs (desktops, laptops on AC) and
  # stopped by exit.sh; see latency.gamePmQos in system/modules/latency.nix.
  # PartOf: stopping or restarting GameBoost also drops the limit, and the
  # kernel drops it by itself if the helper dies.
  systemd.services.gameboost-pmqos = lib.mkIf pmqos.enable {
    description = "GameBoost: limit CPU wake-up latency during a game";
    partOf = [ "gameboost.service" ];

    serviceConfig = {
      Type = "notify";
      ExecStart =
        "${gameboost}/libexec/gameboost/gameboost-pmqos ${toString pmqos.maxLatencyUs}";
      TimeoutStartSec = "5s";

      # Root only to open the root-only /dev/cpu_dma_latency; nothing else.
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

  # Started by start.sh for the game's user (uid >= 1000) and stopped by
  # exit.sh: the desktop doesn't dim, lock or suspend for idle during a game
  # (see src/gameboost-inhibit.c). PartOf: stopping GameBoost releases it.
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

  # Game mode as two targets: start.sh starts gameboost-game.target, which
  # stops gameboost-idle.target and with it every unit that is PartOf it;
  # exit.sh starts the idle target again, and with it what it wants. A unit
  # listed here also starts at boot and after every game, and a
  # socket-activated service is listed by its socket. Hold, PM QoS and the
  # maintenance freeze stay with start.sh and exit.sh: the hold relies on a
  # failing start, and the slice is frozen, not stopped.
  systemd.targets.gameboost-game = {
    description = "GameBoost: a game is running";
    conflicts = [ "gameboost-idle.target" ];
    # Not with gameboost.service: a restart during a game keeps game mode.
  };
  # Started by gameboost.service at boot (ExecStartPre) and by exit.sh, not
  # wanted by multi-user.target: nixos-rebuild switch starts every active
  # target again, which would pull it in, stop the game target and end the
  # game's settings mid-game. For the same reason the units below are wanted
  # only by this target, not by sockets.target or multi-user.target.
  systemd.targets.gameboost-idle = {
    description = "GameBoost: no game running";
    conflicts = [ "gameboost-game.target" ];
  };
  # Printing waits until the game ends: cupsd exits when idle by itself, but
  # its socket would start it again for the next job. cups.path (upstream's,
  # which NixOS doesn't enable) starts cupsd again after the game when it
  # left jobs pending; it is stopped during the game, where it would.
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

  # Nix builds get a top-level slice of their own, which start.sh can demote
  # against the game during play (demote_nix_daemon).
  systemd.slices.builds.description = "Nix builds";
  systemd.services.nix-daemon.serviceConfig.Slice = "builds.slice";

  # After a suspend, tell the daemon to apply the game settings again (adapt.sh
  # resume): the GPU, CPU and storage settings may not survive it.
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

  # A charger plugged in or pulled during a game: the daemon waits 2 s for the
  # supply to settle, then adapt.sh applies the AC settings or drops the
  # ones that only make sense on AC (hold, PM QoS, power files). Shipped on
  # every machine; without a mains supply the rule never fires. RUN, not
  # SYSTEMD_WANTS: systemd acts on a device's wants only when it appears, and
  # a supply is there from boot. No start limit: USB-C power negotiation
  # sends bursts of change events, and the last one must not be dropped.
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

    # Used only by the hook scripts; the daemon itself needs nothing.
    path = with pkgs; [
      bash
      coreutils   # id
      procps      # pgrep
      psmisc      # killall
      systemd     # loginctl
      util-linux  # renice, ionice, setpriv
      libnotify   # notify-send
    ];

    # Tells start.sh whether gameboost-pmqos exists. exit.sh reads no
    # environment: it restores what start.sh recorded.
    environment.GAMEBOOST_PMQOS = if pmqos.enable then "1" else "0";
    # Tells start.sh which desktop's session to adjust for the game (KWin
    # effects under Plasma, the compositor's priority under COSMIC).
    environment.GAMEBOOST_DESKTOP = config.dotfiles.desktop;
    # gameboostd's patterns are byte-wise (as checked at build time), and the
    # hook scripts expect C collation; also reaches ExecStopPost's exit.sh.
    environment.LC_ALL = "C";

    serviceConfig = {
      Type = "simple";

      # The patterns are passed on the command line: escapeSystemdExecArgs
      # quotes them and escapes the "\", "$" and "%" systemd would expand.
      ExecStart = utils.escapeSystemdExecArgs ([ daemon ] ++ patternArgs ++ [
        "-d" "${gameboost}/libexec/gameboost"
        "-f" flag
      ]);

      # The daemon runs exit.sh itself when it stops. This covers a crash, a
      # SIGKILL, or an exit.sh past its deadline: exit.sh does nothing when
      # no game mode flag or record is left. -R gives it normal priority
      # (the unit's below reaches ExecStopPost too).
      ExecStopPost = "-${daemon} -R ${gameboost}/libexec/gameboost/exit.sh";
      # No game yet: what waits for the end of a game starts (see
      # gameboost-idle.target).
      ExecStartPre = "-${pkgs.systemd}/bin/systemctl start --no-block gameboost-idle.target";

      # exit.sh's 8 s deadline plus the SIGTERM/SIGKILL escalation fits.
      TimeoutStopSec = "15s";

      Restart = "on-failure";
      RestartSec = "2s";

      # Root-owned /run/gameboost holds the "game mode active" flag (it
      # blocks auto-upgrades and maintenance) and exit.sh's records. Kept
      # across restarts, so a restarted daemon can still restore what a
      # killed one changed; /run itself is cleared at boot.
      RuntimeDirectory = "gameboost";
      RuntimeDirectoryPreserve = "yes";

      # Lowest CPU and I/O priority for the daemon itself. It resets hook
      # scripts to normal priority, so they are not starved while a game
      # saturates the CPU. No CPUWeight=/IOWeight=: a group weight would
      # throttle the hooks too (to ~1% of system.slice during a build), and
      # the daemon's own runtime is negligible.
      Nice = 19;
      CPUSchedulingPolicy = "idle";
      IOSchedulingClass = "idle";
      IOSchedulingPriority = 7;

      # Cheap, and makes `systemctl status` show memory use. CPU accounting
      # is always on: systemd 258 removed CPUAccounting= and warns about it.
      MemoryAccounting = true;
    };
  };
}
