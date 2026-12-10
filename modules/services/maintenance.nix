{ config, lib, pkgs, ... }:

# Unattended background maintenance: nix-gc, nix-optimise, fstrim and
# fwupd-refresh. It all runs in an idle-priority slice and waits while a
# game is active (GameBoost's running.flag), catching up afterwards.
#
# A run that systemd skips still counts as run for the timer (Persistent=
# only catches up runs missed while the machine was off), so skipping a
# weekly timer would push the job back a whole week. Instead each timer
# fires daily and starts NAME-scheduled.service, which starts the job once
# its last successful run is old enough: a job that lands during play
# retries the next day. Manual starts (`systemctl start nix-gc`) go straight
# to the job and only wait for a running game.

let
  stampDir = "/var/lib/gameboost-maint";
  systemctl = "${config.systemd.package}/bin/systemctl";
  fwupd = config.services.fwupd;

  gate = pkgs.writeShellApplication {
    name = "gameboost-maint-gate";
    text = ''
      # gameboost-maint-gate game                 (the job's ExecCondition)
      # gameboost-maint-gate due NAME MIN_AGE_S   (NAME-scheduled's ExecCondition)
      # gameboost-maint-gate done NAME            (the job's ExecStartPost)
      if [[ $1 != "done" && -e /run/gameboost/running.flag ]]; then
        echo "A game is running (GameBoost); skipping until the next check."
        exit 1
      fi

      case $1 in
        due)
          # A missing, unreadable or future stamp means "due".
          if read -r last 2>/dev/null < "${stampDir}/$2" && [[ $last =~ ^[0-9]+$ ]] &&
            ((EPOCHSECONDS - last >= 0 && EPOCHSECONDS - last < $3)); then
            echo "Last run $(((EPOCHSECONDS - last) / 3600))h ago; not due yet."
            exit 1
          fi
          ;;
        done)
          stamp="${stampDir}/$2"
          printf '%s\n' "$EPOCHSECONDS" > "$stamp.tmp" && mv -f "$stamp.tmp" "$stamp"
          ;;
      esac
    '';
  };

  # A little under a week, so the timers' random delays never push a run
  # back by a whole extra day.
  week = 6 * 86400 + 12 * 3600;

  # "+": run as root even for units with User= or a read-only filesystem.
  gameCheck = "+${lib.getExe gate} game";
  stampDone = name: "+${lib.getExe gate} done ${name}";

  # The job waits for a running game and stamps each successful run (in a
  # oneshot, ExecStartPost runs only after ExecStart succeeded). NAME.timer
  # starts NAME-scheduled.service instead, which starts the job when due.
  gated = name: minAge: {
    services.${name}.serviceConfig = {
      ExecCondition = gameCheck;
      ExecStartPost = [ (stampDone name) ];
    };
    services."${name}-scheduled" = {
      description = "Start ${name}.service if it is due";
      serviceConfig = {
        Type = "oneshot";
        ExecCondition = "+${lib.getExe gate} due ${name} ${toString minAge}";
        ExecStart = "${systemctl} start --no-block ${name}.service";
      };
    };
    timers.${name}.timerConfig.Unit = "${name}-scheduled.service";
  };
in
{
  # Garbage collection, weekly in effect: checked daily, and run once the
  # last run is a week old and no game is active (see above).
  nix.gc = {
    automatic = true;
    dates = "daily";
    options = "--delete-older-than 14d";
  };

  # Deduplicate the store in a background run right after each weekly GC
  # (nix-gc starts it, below), not during every build and download
  # (auto-optimise-store). No timer of its own: the nix-optimise unit exists
  # whenever Nix is enabled.
  nix.optimise.automatic = false;

  # Daily checks, like nix.gc.dates above and the fwupd-refresh timer below.
  services.fstrim.interval = "daily";

  services.fwupd.daemonSettings = lib.mkIf fwupd.enable {
    # Exit 2 min after the last request instead of 5.
    IdleTimeout = 120;
    # ModemManager is off.
    DisabledPlugins = [ "modem_manager" ];
  };

  systemd = lib.mkMerge [
    {
      # Unattended Nix work (auto-upgrade, GC, store optimise) runs in an
      # idle-priority slice so it only uses CPU that the desktop is not using.
      slices.background = {
        description = "Idle-priority background maintenance";
        sliceConfig = {
          CPUWeight = "idle";
          # Reclaim within the slice first instead of evicting the desktop's
          # and Steam's page cache. Throttles, never kills. Counts anonymous
          # memory too, so it is an absolute size that an evaluation
          # (1.5-3 GB) still fits in on any machine; a percentage would
          # throttle it on 8 GB.
          MemoryHigh = "4G";
        };
      };

      tmpfiles.rules = [ "d ${stampDir} 0755 root root -" ];

      services.nix-gc.serviceConfig = {
        Slice = "background.slice";
        IOSchedulingClass = "idle";
        # Store deduplication right after each GC that actually ran (never
        # after a skipped one), so it never hashes paths the GC is about to
        # delete.
        ExecStartPost = [ "${systemctl} start --no-block nix-optimise.service" ];
      };

      services.nix-optimise.serviceConfig = {
        Slice = "background.slice";
        ExecCondition = gameCheck;
      };
    }
    (gated "nix-gc" week)
    (lib.mkIf config.services.fstrim.enable (gated "fstrim" week))

    # fwupd's refresh timer fires hourly, and each run starts the fwupd daemon
    # (loads its plugins, probes every device) although the metadata is only
    # downloaded once it is a day old. The timer only checks daily; the run
    # itself is weekly and waits for a running game (gated, above). --force
    # skips only the daemon's own age check.
    (lib.mkIf fwupd.enable (lib.mkMerge [
      {
        timers.fwupd-refresh.timerConfig.OnCalendar = [ "" "daily" ];
        services.fwupd-refresh.serviceConfig.ExecStart = [
          ""
          "${fwupd.package}/bin/fwupdmgr refresh --force"
        ];
      }
      (gated "fwupd-refresh" week)
    ]))
  ];
}
