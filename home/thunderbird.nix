{ ... }:

{
  programs.thunderbird = {
    enable = true;

    policies = {
      DisableTelemetry = true;
      DisableDataCollectionSettings = true;

      InAppNotification.Disabled = true;

      Preferences = {
        "mailnews.start_page.enabled" = {
          Value = false;
          Status = "default";
        };

        "mailnews.database.global.indexer.enabled" = {
          Value = false;
          Status = "default";
        };

        "mail.chat.enabled" = {
          Value = false;
          Status = "default";
        };

        "mail.shell.checkDefaultClient" = {
          Value = false;
          Status = "default";
        };
      };

      ExtensionSettings."farahats9@yahoo.com".installation_mode = "blocked";
    };
  };
}
