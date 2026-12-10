{ config, lib, osConfig, pkgs, ... }:

lib.mkIf (osConfig.dotfiles.desktop == "plasma") {
  programs.plasma.workspace = {
    lookAndFeel = "org.kde.breezedark.desktop";
    colorScheme = "BreezeDark";

    splashScreen = {
      engine = "none";
      theme = "None";
    };

    wallpaperSlideShow = {
      # Cropped to the monitor at login by display-fit.nix; this link points
      # at the crops (or at the originals when no monitor could be read).
      path = "${config.xdg.dataHome}/wallpapers/slideshow";
      interval = 1200;
    };
  };

  # The look-and-feel apply (apply_themes, priority 1) writes Breeze's splash
  # back into ksplashrc, so turn it off again right after.
  programs.plasma.startup.startupScript."ksplash_none" = {
    priority = 8;
    text = ''
      ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file ksplashrc --group KSplash --key Engine none
      ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file ksplashrc --group KSplash --key Theme None
    '';
  };

  # Each login sends the splash three progress calls over D-Bus. Plasma's own
  # activation file for its name starts plasma_waitforname, which then sits in
  # a transient unit for 60 s waiting for a splash that never starts. Point
  # activation at the splash unit instead: it is masked (system.nix), so the
  # calls fail at once and nothing starts. Only while it is masked: unmasked,
  # this file would start the splash on the first call, even with Engine=none.
  # dbus-broker uses SystemdService; Exec is for dbus-daemon without systemd.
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
