{ lib, osConfig, ... }:

lib.mkIf (osConfig.dotfiles.desktop == "plasma") {
  xdg.dataFile = {
    "kwin/scripts/mastertile".source =
      ./files/kwin/mastertile;

    "kwin/effects/mastertile_effect".source =
      ./files/kwin/mastertile-effect;
  };

  programs.plasma.configFile = {
    # Disable Akonadi-dependent KRunner plugins, the file search (Baloo
    # indexing is off: it only answers "not supported", but keeps a resident
    # baloorunner process after the first search) and app-store suggestions
    # (no AppStream catalog on NixOS, and Discover is not installed).
    krunnerrc.Plugins = {
      "org.kde.events_runnerEnabled" = false;
      kabccontactsEnabled = false;
      baloosearchEnabled = false;
      krunner_appstreamEnabled = false;
    };

    # kded modules with nothing to do here (KF6 still reads kded5rc):
    # - Keyboard LED accent colour (off): starts a root HID helper at login.
    # - inotify limit survey: reads every fd of every process every 10 min,
    #   for a "limit low" warning the configured limits never reach.
    # - Print manager: renews a CUPS subscription every hour, which keeps
    #   socket-activated cupsd from ever exiting.
    # freespacenotifier stays; GameBoost unloads it during games.
    kded5rc = {
      Module-kameleon.autoload = false;
      Module-inotify.autoload = false;
      Module-printmanager.autoload = false;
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

    # Don't record opened files and apps (Recent files in the launcher and
    # Dolphin). 2 = remember no applications.
    kactivitymanagerd-pluginsrc."Plugin-org.kde.ActivityManager.Resources.Scoring"."what-to-remember" = 2;

    kdeglobals.KDE.AnimationDurationFactor = 0.5;
    kdeglobals.KScreen.ScaleFactor = 1.15;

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

      # Allow legacy X11/XWayland applications to listen for mouse buttons.
      Xwayland.XwaylandEavesdropsMouse = true;
    };
  };
}
