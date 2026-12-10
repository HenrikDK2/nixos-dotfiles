{ lib, osConfig, pkgs, ... }:

lib.mkIf (osConfig.dotfiles.desktop == "plasma") {
  home.packages = [
    # The base Monaspace families only. The Frozen, Var and other NF builds
    # of the full superfamily are about 670 MB that nothing names, and every
    # font in the profile is re-indexed by fc-cache whenever
    # home-manager-path builds (684 faces -> about 220).
    pkgs.monaspace.static
    # fastfetch's Kernel, Packages and CPU icons are Nerd Font glyphs that
    # fontconfig takes from Monaspace Argon NF by fallback. Keep its four
    # standard styles so those icons render exactly as before (Symbols Nerd
    # Font draws them about 1.4x larger, not fitted to the terminal cell).
    (pkgs.runCommandLocal "monaspace-argon-nf" { } ''
      install -Dm444 -t $out/share/fonts/opentype \
        ${pkgs.monaspace.nerdfonts}/share/fonts/opentype/MonaspaceArgonNF-{Regular,Bold,Italic,BoldItalic}.otf
    '')
  ];

  programs.konsole = {
    enable = true;
    defaultProfile = "Clean";

    extraConfig = {
      KonsoleWindow.ShowMenuBarByDefault = false;
      MainWindow.MenuBar = "Disabled";
    };

    customColorSchemes.Clean = {
      General = {
        Description = "Clean";
        Blur = true;
        Opacity = 0.7;
        ColorRandomization = false;
      };

      # Breeze-compatible dark palette
      Background.Color = "35,38,39";
      BackgroundFaint.Color = "49,54,59";
      BackgroundIntense.Color = "0,0,0";

      Foreground.Color = "252,252,252";
      ForegroundFaint.Color = "239,240,241";
      ForegroundIntense.Color = "61,174,233";

      Color0.Color = "35,38,39";
      Color0Faint.Color = "49,54,59";
      Color0Intense.Color = "127,140,141";

      Color1.Color = "237,21,21";
      Color1Faint.Color = "120,50,40";
      Color1Intense.Color = "192,57,43";

      Color2.Color = "17,209,22";
      Color2Faint.Color = "23,162,98";
      Color2Intense.Color = "28,220,154";

      Color3.Color = "246,116,0";
      Color3Faint.Color = "182,86,25";
      Color3Intense.Color = "253,188,75";

      Color4.Color = "29,153,243";
      Color4Faint.Color = "27,102,143";
      Color4Intense.Color = "61,174,233";

      Color5.Color = "155,89,182";
      Color5Faint.Color = "97,74,115";
      Color5Intense.Color = "142,68,173";

      Color6.Color = "26,188,156";
      Color6Faint.Color = "24,108,96";
      Color6Intense.Color = "22,160,133";

      Color7.Color = "252,252,252";
      Color7Faint.Color = "99,104,109";
      Color7Intense.Color = "255,255,255";
    };

    profiles.Clean = {
      colorScheme = "Clean";

      font = {
        name = "Monaspace";
        size = 14;
      };

      extraConfig = {
        Scrolling.ScrollBarPosition = 2;
      };
    };
  };
}
