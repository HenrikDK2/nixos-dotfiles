{ config, lib, ... }:

let
  fwupd = config.services.fwupd;
in
{
  config = lib.mkIf fwupd.enable {
    # fwupd's refresh timer fires hourly, and each run starts the fwupd daemon
    # (loads its plugins, probes every device) although the metadata is only
    # downloaded once it is a day old. The timer only checks daily; the run
    # itself is weekly and waits for a running game (gameboost/maintenance.nix).
    # --force skips only the daemon's own age check.
    systemd = {
      timers.fwupd-refresh.timerConfig.OnCalendar = [ "" "daily" ];

      services.fwupd-refresh.serviceConfig.ExecStart = [
        ""
        "${fwupd.package}/bin/fwupdmgr refresh --force"
      ];
    };

    services.fwupd.daemonSettings = {
      # Exit 2 min after the last request instead of 5.
      IdleTimeout = 120;
      # ModemManager is off.
      DisabledPlugins = [ "modem_manager" ];
    };
  };
}
