{ config, lib, pkgs, ... }:

let
  pmqos = config.latency.gamePmQos;

  gameboost = pkgs.stdenv.mkDerivation {
    name = "gameboost";

    # Only the C sources and hook scripts: edits to the Nix files don't
    # rebuild the package.
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [ ./src ./scripts ];
    };

    dontConfigure = true;

    # libsystemd for gameboost-hold and gameboost-pmqos (sd_notify);
    # gameboostd itself links just libc.
    buildInputs = [ pkgs.systemd ];

    # Dynamically linked on purpose: libc pages are shared with every other
    # process, so the daemon's real footprint (PSS) is ~220 KB versus ~810 KB
    # for a static build, whose private copy of libc code counts in full.
    buildPhase = ''
      runHook preBuild

      $CC -O2 -s -Wall src/gameboostd.c -o gameboostd
      $CC -O2 -s -Wall src/gameboost-hold.c -o gameboost-hold -lsystemd
      $CC -O2 -s -Wall src/gameboost-pmqos.c -o gameboost-pmqos -lsystemd

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      install -d "$out/libexec/gameboost"

      install -m755 gameboostd gameboost-hold gameboost-pmqos \
        scripts/main.sh scripts/start.sh scripts/exit.sh scripts/notify.sh \
        "$out/libexec/gameboost/"
      # Sourced by the hook scripts, or run through python3: not executables.
      install -m644 scripts/session.sh scripts/pageout.py "$out/libexec/gameboost/"

      runHook postInstall
    '';
  };
in
{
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
      text = builtins.readFile ./scripts/status.sh;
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

  systemd.services.gameboost = {
    description = "GameBoost game performance monitor";

    wantedBy = [ "graphical.target" ];

    after = [
      "graphical.target"
    ];

    # Used only by the one-shot hook scripts; the daemon itself needs nothing.
    path = with pkgs; [
      bash
      coreutils   # id
      procps      # pgrep
      psmisc      # killall
      systemd     # loginctl
      util-linux  # renice, ionice, setpriv
      libnotify   # notify-send
      python3     # pageout.py (process_madvise through ctypes)
    ];

    # Tells start.sh and exit.sh whether gameboost-pmqos exists.
    environment.GAMEBOOST_PMQOS = if pmqos.enable then "1" else "0";
    # Tells start.sh and exit.sh which desktop's session to adjust for the
    # game (KWin effects under Plasma, the compositor's priority under COSMIC).
    environment.GAMEBOOST_DESKTOP = config.dotfiles.desktop;

    serviceConfig = {
      Type = "simple";

      ExecStart =
        "${pkgs.bash}/bin/bash ${gameboost}/libexec/gameboost/main.sh";

      # The daemon runs exit.sh itself on SIGTERM. This covers a crash or
      # SIGKILL while game mode was active.
      ExecStopPost =
        "-${pkgs.bash}/bin/bash -c '[ -f /run/gameboost/running.flag ] && exec ${gameboost}/libexec/gameboost/exit.sh || true'";

      Restart = "on-failure";
      RestartSec = "2s";

      # Root-owned /run/gameboost holds the "game mode active" flag.
      # Primarily used to block auto-upgrades, and determine if game is running.
      RuntimeDirectory = "gameboost";

      # Lowest CPU priority. Hook scripts are reset to normal priority by the
      # daemon so they are not starved while a game saturates the CPU.
      Nice = 19;
      CPUWeight = 1;
      CPUSchedulingPolicy = "idle";

      # Lowest I/O priority
      IOWeight = 1;
      IOSchedulingClass = "idle";
      IOSchedulingPriority = 7;

      # Cheap, and makes `systemctl status` show CPU and memory use.
      CPUAccounting = true;
      MemoryAccounting = true;
    };
  };
}
