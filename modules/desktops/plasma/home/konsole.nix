{ flakePkgs, helpers, host, theme, lib, pkgs, ... }:

lib.mkIf host.isPlasma {
  home.packages = [
    # Base families only; the full set adds ~670 MB nothing uses, all re-indexed
    # by fc-cache on every home-manager-path build.
    pkgs.monaspace.static
    # Nerd Font glyphs for fastfetch's icons (internal/packages/monaspace-argon-nf.nix).
    flakePkgs.monaspace-argon-nf
  ];

  programs.konsole = {
    enable = true;
    defaultProfile = "Clean";

    extraConfig = {
      KonsoleWindow.ShowMenuBarByDefault = false;
      MainWindow.MenuBar = "Disabled";
    };

    # Shared palette (desktops/common/files/theme.nix).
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
