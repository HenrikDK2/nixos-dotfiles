{ config, lib, pkgs, ... }:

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

  week = 6 * 86400 + 12 * 3600;

  gameCheck = "+${lib.getExe gate} game";
  stampDone = name: "+${lib.getExe gate} done ${name}";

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
  nix.gc = {
    automatic = true;
    dates = "daily";
    options = "--delete-older-than 14d";
  };

  nix.optimise.automatic = false;

  services.fstrim.interval = "daily";

  services.fwupd.daemonSettings = {
    IdleTimeout = 120;
    DisabledPlugins = [ "modem_manager" ];
  };

  systemd = lib.mkMerge [
    {
      slices.background = {
        description = "Idle-priority background maintenance";
        sliceConfig = {
          CPUWeight = "idle";
          MemoryHigh = "4G";
        };
      };

      tmpfiles.rules = [ "d ${stampDir} 0755 root root -" ];

      services.nix-gc.serviceConfig = {
        Slice = "background.slice";
        IOSchedulingClass = "idle";
        ExecStartPost = [ "${systemctl} start --no-block nix-optimise.service" ];
      };

      services.nix-optimise.serviceConfig = {
        Slice = "background.slice";
        ExecCondition = gameCheck;
      };
    }
    (gated "nix-gc" week)
    (gated "fstrim" week)

    {
      timers.fwupd-refresh.timerConfig.OnCalendar = [ "" "daily" ];
      services.fwupd-refresh.serviceConfig.ExecStart = [
        ""
        "${fwupd.package}/bin/fwupdmgr refresh --force"
      ];
    }
    (gated "fwupd-refresh" week)
  ];
}
