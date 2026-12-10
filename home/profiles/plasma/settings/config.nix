{ ... }:

{
  xdg.dataFile = {
    "kwin/scripts/mastertile".source =
      ../kwin-scripts/mastertile;

    "kwin/effects/mastertile_effect".source =
      ../kwin-scripts/mastertile-effect;
  };

  programs.plasma.configFile = {
    krunnerrc.Plugins = {
      "org.kde.events_runnerEnabled" = false;
      kabccontactsEnabled = false;
      baloosearchEnabled = false;
      krunner_appstreamEnabled = false;
    };

    kded5rc = {
      Module-kameleon.autoload = false;
      Module-inotify.autoload = false;
      Module-printmanager.autoload = false;
      Module-appmenu.autoload = false;
      Module-baloosearchmodule.autoload = false;
      Module-screenreader.autoload = false;
      Module-donationmessage.autoload = false;
      Module-smbwatcher.autoload = false;
      Module-remotenotifier.autoload = false;
      Module-wpad_detector.autoload = false;
      Module-lookandfeelautoswitcher.autoload = false;
      Module-plasma_accentcolor_service.autoload = false;
    };

    klipperrc.General = {
      KeepClipboardContents = false;
      MaxClipItems = 1;
    };

    baloofilerc."Basic Settings"."Indexing-Enabled" = false;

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

      Xwayland.XwaylandEavesdropsMouse = true;
    };
  };
}
