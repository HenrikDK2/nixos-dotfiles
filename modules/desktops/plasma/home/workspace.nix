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
}
