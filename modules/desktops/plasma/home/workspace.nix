{ config, host, lib, osConfig, pkgs, ... }:

lib.mkIf host.isPlasma {
  programs.plasma.workspace = {
    lookAndFeel = "org.kde.breezedark.desktop";
    colorScheme = "BreezeDark";

    splashScreen = {
      engine = "none";
      theme = "None";
    };

    wallpaperSlideShow = {
      # Crops made at login by display-fit.nix (originals if no monitor was read).
      path = "${config.xdg.dataHome}/wallpapers/slideshow";
      interval = 1200;
    };
  };

  # The look-and-feel apply (priority 1) writes Breeze's splash back to ksplashrc.
  programs.plasma.startup.startupScript."ksplash_none" = {
    priority = 8;
    text = ''
      ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file ksplashrc --group KSplash --key Engine none
      ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file ksplashrc --group KSplash --key Theme None
    '';
  };

  # Else plasma_waitforname waits 60 s each login for a splash that never starts.
  # Activating the masked unit (system.nix) fails at once; only safe while masked.
  xdg.dataFile."dbus-1/services/org.kde.KSplash.service" =
    lib.mkIf (!(osConfig.systemd.user.services.plasma-ksplash.enable or true)) {
      text = ''
        [D-BUS Service]
        Name=org.kde.KSplash
        Exec=${pkgs.coreutils}/bin/false
        SystemdService=plasma-ksplash.service
      '';
    };
}
