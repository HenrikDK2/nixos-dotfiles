{ config, lib, osConfig, ... }:

{
  config = lib.mkIf (lib.elem "communication" config.dotfiles.bundles) {
    programs.thunderbird = {
      enable = true;

      policies = {
        DisableTelemetry = true;
        DisableDataCollectionSettings = true;

        # No donation, survey or news pop-ups: Thunderbird stops fetching them
        # at startup and every 6 hours.
        InAppNotification.Disabled = true;

        # Prefs go through policies because HM's `settings` only reach profiles
        # declared here, and there are none. "default" only changes the default:
        # each can still be turned back on in Settings.
        Preferences = {
          # Thunderbird starts at login; by default it then loads the online
          # start page (live.thunderbird.net) in the message pane.
          "mailnews.start_page.enabled" = {
            Value = false;
            Status = "default";
          };

          # Global search (Gloda): indexes every message in the background after
          # each mail batch, and its sqlite file keeps growing. Quick Filter and
          # folder search still work.
          "mailnews.database.global.indexer.enabled" = {
            Value = false;
            Status = "default";
          };

          # Chat (Matrix, XMPP, IRC) isn't used.
          "mail.chat.enabled" = {
            Value = false;
            Status = "default";
          };

          # No default-client check at every start.
          "mail.shell.checkDefaultClient" = {
            Value = false;
            Status = "default";
          };
        };

        ExtensionSettings."farahats9@yahoo.com" =
          if osConfig.dotfiles.desktop == "stilra" then {
            installation_mode = "blocked";
          } else {
            install_url = "https://addons.thunderbird.net/thunderbird/downloads/latest/simple-startup-minimizer/latest.xpi";
            installation_mode = "force_installed";
          };
      };
    };

    # finalPackage, not pkgs.thunderbird: only it carries the policies above
    # (telemetry off, startup minimizer on tray-based desktops).
    dotfiles.autostart.thunderbird = {
      name = "Thunderbird";
      exec = "${config.programs.thunderbird.finalPackage}/bin/thunderbird";
    };
  };
}
