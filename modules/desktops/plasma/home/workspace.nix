{ lib, osConfig, pkgs, ... }:

lib.mkIf (osConfig.dotfiles.desktop == "plasma") {
  programs.plasma.workspace = {
    lookAndFeel = "org.kde.breezedark.desktop";
    colorScheme = "BreezeDark";

    splashScreen = {
      engine = "none";
      theme = "None";
    };

    wallpaperSlideShow = {
      # Only a path or string is accepted, hence the interpolation. 7.jpg is
      # 7680x2160; scaling it to the screen's 5120x1440 halves what
      # plasmashell decodes. The PNGs already match and are copied as is.
      path = "${pkgs.runCommand "wallpapers" { nativeBuildInputs = [ pkgs.imagemagick ]; } ''
        mkdir $out
        cp ${./files/Wallpapers}/*.png $out/
        magick ${./files/Wallpapers}/7.jpg -resize '5120x1440^' -gravity center -extent 5120x1440 -quality 92 $out/7.jpg
      ''}";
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
