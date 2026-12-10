{ config, pkgs, ... }:

{
  programs.plasma.workspace = {
    lookAndFeel = "org.kde.breezedark.desktop";
    colorScheme = "BreezeDark";

    splashScreen = {
      engine = "none";
      theme = "None";
    };

    wallpaperSlideShow = {
      path = "${config.xdg.dataHome}/wallpapers/slideshow";
      interval = 1200;
    };
  };

  programs.plasma.startup.startupScript."ksplash_none" = {
    priority = 8;
    text = ''
      ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file ksplashrc --group KSplash --key Engine none
      ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file ksplashrc --group KSplash --key Theme None
    '';
  };

  xdg.dataFile."dbus-1/services/org.kde.KSplash.service" =
    {
      text = ''
        [D-BUS Service]
        Name=org.kde.KSplash
        Exec=${pkgs.coreutils}/bin/false
        SystemdService=plasma-ksplash.service
      '';
    };
}
