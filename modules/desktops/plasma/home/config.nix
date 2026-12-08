{ host, lib, ... }:

lib.mkIf host.isPlasma {
  xdg.dataFile = {
    "kwin/scripts/mastertile".source =
      ./files/kwin/mastertile;

    "kwin/effects/mastertile_effect".source =
      ./files/kwin/mastertile-effect;
  };

  programs.plasma.configFile = {
    # Akonadi runners, file search (Baloo is off, yet baloorunner stays resident
    # after a search) and app-store results (no AppStream catalog or Discover).
    krunnerrc.Plugins = {
      "org.kde.events_runnerEnabled" = false;
      kabccontactsEnabled = false;
      baloosearchEnabled = false;
      krunner_appstreamEnabled = false;
    };

    # kded modules with nothing to do here (KF6 still reads kded5rc).
    kded5rc = {
      Module-kameleon.autoload = false;                    # keyboard LEDs; starts a root helper
      Module-inotify.autoload = false;                     # scans every process's fds every 10 min
      Module-printmanager.autoload = false;                # hourly CUPS renewal keeps cupsd up
      Module-appmenu.autoload = false;                     # no global menu widget
      Module-baloosearchmodule.autoload = false;           # Baloo is off
      Module-screenreader.autoload = false;                # Orca is off
      Module-donationmessage.autoload = false;             # yearly donation pop-up
      Module-smbwatcher.autoload = false;                  # no Samba
      Module-remotenotifier.autoload = false;              # remote:/ folder watcher
      Module-wpad_detector.autoload = false;               # proxy lookups on network changes
      Module-lookandfeelautoswitcher.autoload = false;     # fixed Breeze Dark
      Module-plasma_accentcolor_service.autoload = false;  # accent colour from wallpaper
    };

    # Don't keep clipboard history.
    klipperrc.General = {
      KeepClipboardContents = false;
      MaxClipItems = 1;
    };

    baloofilerc."Basic Settings"."Indexing-Enabled" = false;

    # Don't record opened files/apps for Recent lists; 2 = remember none.
    kactivitymanagerd-pluginsrc."Plugin-org.kde.ActivityManager.Resources.Scoring"."what-to-remember" = 2;

    kdeglobals.KDE.AnimationDurationFactor = 0.5;

    kwinrc = {
      Plugins = {
        mastertileEnabled = true;
        mastertile_effectEnabled = true;
      };

      ModifierOnlyShortcuts.Meta = "";

      Windows = {
        FocusPolicy = "FocusFollowsMouse";
        DelayFocusInterval = 0;
      };

      # Let XWayland apps listen for mouse buttons.
      Xwayland.XwaylandEavesdropsMouse = true;
    };
  };
}
