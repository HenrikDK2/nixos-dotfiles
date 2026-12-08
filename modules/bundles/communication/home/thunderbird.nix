{ config, host, user, lib, ... }:

{
  config = lib.mkIf (user.has "communication") {
    programs.thunderbird = {
      enable = true;

      policies = {
        DisableTelemetry = true;
        DisableDataCollectionSettings = true;

        # No donation/survey/news pop-ups (fetched at startup and every 6 h).
        InAppNotification.Disabled = true;

        # Policies, since HM `settings` need declared profiles and there are none.
        # Status "default" leaves each re-enableable in Settings.
        Preferences = {
          # Skip loading live.thunderbird.net in the message pane at login.
          "mailnews.start_page.enabled" = {
            Value = false;
            Status = "default";
          };

          # Gloda reindexes in the background and its sqlite keeps growing;
          # Quick Filter and folder search still work.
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
          if host.isStilra then {
            installation_mode = "blocked";
          } else {
            install_url = "https://addons.thunderbird.net/thunderbird/downloads/latest/simple-startup-minimizer/latest.xpi";
            installation_mode = "force_installed";
          };
      };
    };

    # finalPackage, not pkgs.thunderbird: only it carries the policies above.
    dotfiles.autostart.thunderbird = {
      name = "Thunderbird";
      exec = "${config.programs.thunderbird.finalPackage}/bin/thunderbird";
      workspace = 2;
      tileSlot = 1;
    };
  };
}
