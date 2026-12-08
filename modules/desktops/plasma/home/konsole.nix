{ flakePkgs, helpers, host, theme, lib, pkgs, ... }:

lib.mkIf host.isPlasma {
  home.packages = [
    # The base Monaspace families only. The Frozen, Var and other NF builds
    # of the full superfamily are about 670 MB that nothing names, and every
    # font in the profile is re-indexed by fc-cache whenever
    # home-manager-path builds (684 faces -> about 220).
    pkgs.monaspace.static
    # Nerd Font glyphs for fastfetch's icons (packages/monaspace-argon-nf.nix).
    flakePkgs.monaspace-argon-nf
  ];

  programs.konsole = {
    enable = true;
    defaultProfile = "Clean";

    extraConfig = {
      KonsoleWindow.ShowMenuBarByDefault = false;
      MainWindow.MenuBar = "Disabled";
    };

    # The shared palette (desktops/common/files/theme.nix).
    customColorSchemes.Clean = {
      General = {
        Description = "Clean";
        Blur = theme.terminal.blur;
        Opacity = theme.terminal.opacity;
        ColorRandomization = false;
      };
    } // helpers.theme.konsoleColors theme.terminal;

    profiles.Clean = {
      colorScheme = "Clean";

      font = {
        name = "Monaspace";
        size = theme.terminal.fontSize;
      };

      extraConfig = {
        Scrolling.ScrollBarPosition = 2;
      };
    };
  };
}
