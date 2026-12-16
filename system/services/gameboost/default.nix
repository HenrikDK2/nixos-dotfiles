{ config, lib, pkgs, utils, ... }:

let

  patterns = import ./patterns.nix { inherit lib; };
  flag = "/run/gameboost/running.flag";

  gameboost = pkgs.stdenv.mkDerivation {
    name = "gameboost";

    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [ ./src ./scripts ./tests ];
    };

    dontConfigure = true;

    buildInputs = [ pkgs.systemd ];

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

  patternsCheck = pkgs.runCommand "gameboost-patterns-check" { } ''
    export LC_ALL=C
    ${lib.escapeShellArgs ([ daemon "-n" ] ++ patternArgs)} ||
      { echo "gameboost: invalid detection patterns (patterns.nix)" >&2; exit 1; }
    ${lib.escapeShellArgs ([ daemon "-t" ] ++ patternArgs)} \
      < ${./tests/cmdlines.tsv} > log || { grep -v '^\(game\|excluded\|none\)	' log >&2; exit 1; }
    touch $out
  '';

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

  cache.packages.gameboost = { package = gameboost; own = true; };

  systemd.services."user@".serviceConfig.LimitNICE = "-11";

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

  systemd.services.gameboost-hold = {
    description = "GameBoost: hold the performance power profile during a game";
    partOf = [ "gameboost.service" ];
    after = [ "power-profiles-daemon.service" ];

    serviceConfig = {
      Type = "notify";
      ExecStart = "${gameboost}/libexec/gameboost/gameboost-hold";
      TimeoutStartSec = "5s";
      SuccessExitStatus = "3";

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

  systemd.services.gameboost-pmqos = {
    description = "GameBoost: limit CPU wake-up latency during a game";
    partOf = [ "gameboost.service" ];

    serviceConfig = {
      Type = "notify";
      ExecStart =
        "${gameboost}/libexec/gameboost/gameboost-pmqos 2";
      TimeoutStartSec = "5s";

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

  systemd.targets.gameboost-game = {
    description = "GameBoost: a game is running";
    conflicts = [ "gameboost-idle.target" ];
  };
  systemd.targets.gameboost-idle = {
    description = "GameBoost: no game running";
    conflicts = [ "gameboost-game.target" ];
  };
  systemd.sockets.cups = {
    partOf = [ "gameboost-idle.target" ];
    wantedBy = lib.mkForce [ "gameboost-idle.target" ];
  };
  systemd.paths.cups = {
    partOf = [ "gameboost-idle.target" ];
    wantedBy = [ "gameboost-idle.target" ];
  };
  systemd.services.cups = {
    partOf = [ "gameboost-idle.target" ];
  };

  systemd.slices.builds.description = "Nix builds";
  systemd.services.nix-daemon.serviceConfig.Slice = "builds.slice";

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

    path = with pkgs; [
      bash
      coreutils
      procps
      psmisc
      systemd
      util-linux
      libnotify
    ];

    environment.GAMEBOOST_PMQOS = "1";
    environment.LC_ALL = "C";

    serviceConfig = {
      Type = "simple";

      ExecStart = utils.escapeSystemdExecArgs ([ daemon ] ++ patternArgs ++ [
        "-d" "${gameboost}/libexec/gameboost"
        "-f" flag
      ]);

      ExecStopPost = "-${daemon} -R ${gameboost}/libexec/gameboost/exit.sh";
      ExecStartPre = "-${pkgs.systemd}/bin/systemctl start --no-block gameboost-idle.target";

      TimeoutStopSec = "15s";

      Restart = "on-failure";
      RestartSec = "2s";

      RuntimeDirectory = "gameboost";
      RuntimeDirectoryPreserve = "yes";

      Nice = 19;
      CPUSchedulingPolicy = "idle";
      IOSchedulingClass = "idle";
      IOSchedulingPriority = 7;

      MemoryAccounting = true;
    };
  };
}
