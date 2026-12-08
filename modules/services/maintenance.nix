{ config, lib, pkgs, ... }:

# Background maintenance (nix-gc, nix-optimise, fstrim, fwupd-refresh), paused during games.
# Timers fire daily and run the job once its last success is old enough; a skipped
# weekly timer would otherwise count as run and wait a whole week.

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

  # Under a week, so timer random delays never push a run back a day.
  week = 6 * 86400 + 12 * 3600;

  # "+": run as root even in units with User= or a read-only filesystem.
  gameCheck = "+${lib.getExe gate} game";
  stampDone = name: "+${lib.getExe gate} done ${name}";

  # The job skips during games and stamps each success; its timer starts it only when due.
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
  # Weekly in effect: checked daily (see gated).
  nix.gc = {
    automatic = true;
    dates = "daily";
    options = "--delete-older-than 14d";
  };

  # No timer: nix-gc starts nix-optimise after each run (below).
  nix.optimise.automatic = false;

  services.fstrim.interval = "daily";

  services.fwupd.daemonSettings = lib.mkIf fwupd.enable {
    IdleTimeout = 120;
    # ModemManager is off.
    DisabledPlugins = [ "modem_manager" ];
  };

  systemd = lib.mkMerge [
    {
      # Shared by auto-upgrade, GC and store optimise.
      slices.background = {
        description = "Idle-priority background maintenance";
        sliceConfig = {
          CPUWeight = "idle";
          # Reclaim here before evicting the desktop's cache; throttles, never kills.
          # Absolute so an evaluation (1.5-3 GB) fits; a percentage would throttle on 8 GB.
          MemoryHigh = "4G";
        };
      };

      tmpfiles.rules = [ "d ${stampDir} 0755 root root -" ];

      services.nix-gc.serviceConfig = {
        Slice = "background.slice";
        IOSchedulingClass = "idle";
        # Only after a GC that ran, so it never hashes paths about to be deleted.
        ExecStartPost = [ "${systemctl} start --no-block nix-optimise.service" ];
      };

      services.nix-optimise.serviceConfig = {
        Slice = "background.slice";
        ExecCondition = gameCheck;
      };
    }
    (gated "nix-gc" week)
    (lib.mkIf config.services.fstrim.enable (gated "fstrim" week))

    # Upstream's hourly timer starts the daemon (probing every device) each time.
    # Weekly via gated instead; --force skips only fwupd's own age check.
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
