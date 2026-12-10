{ lib, osConfig, ... }:

lib.mkIf (osConfig.dotfiles.desktop == "plasma") {
  programs.plasma.panels = [
    {
      location = "left";
      height = 56;

      widgets = [
        "org.kde.plasma.kickoff"

        {
          iconTasks.behavior.showTasks = {
            onlyInCurrentActivity = false;
            onlyInCurrentDesktop = false;
            onlyInCurrentScreen = false;
          };
        }

        "org.kde.plasma.marginsseparator"

        # Generic form: the typed systemTray module can't set knownItems, and
        # without it Plasma auto-adds every default applet it hasn't seen yet
        # (camera indicator, print manager, ...).
        {
          name = "org.kde.plasma.systemtray";
          config.General = {
            extraItems = [
              "org.kde.plasma.clipboard" # only there by auto-add; Klipper needs it
              "org.kde.plasma.devicenotifier"
              "org.kde.plasma.mediacontroller"
              "org.kde.plasma.networkmanagement"
              "org.kde.plasma.notifications"
              "org.kde.plasma.volume"
              "org.kde.plasma.battery" # also the power-profile switcher and peripheral batteries
            ];

            knownItems = [
              "org.kde.plasma.battery"
              "org.kde.plasma.brightness"
              "org.kde.plasma.cameraindicator"
              "org.kde.plasma.clipboard"
              "org.kde.plasma.devicenotifier"
              "org.kde.plasma.dwellclicker"
              "org.kde.plasma.keyboardindicator"
              "org.kde.plasma.keyboardlayout"
              "org.kde.kscreen"
              "org.kde.plasma.manage-inputmethod"
              "org.kde.plasma.mediacontroller"
              "org.kde.plasma.networkmanagement"
              "org.kde.plasma.notifications"
              "org.kde.plasma.printmanager"
              "org.kde.plasma.volume"
              "org.kde.plasma.weather"
              "org.kde.plasma.bluetooth"
            ];
          };
        }

        {
          digitalClock = {
            time.format = "24h";
            date.enable = false;

            calendar = {
              firstDayOfWeek = "monday";
              plugins = [];
            };
          };
        }
      ];
    }
  ];
}
