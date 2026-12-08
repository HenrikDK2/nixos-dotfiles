# Alacritty, matching the Konsole "Clean" profile on Plasma: the same
# palette, size, opacity and blur (desktops/common/files/theme.nix).
{ flakePkgs, helpers, host, theme, lib, pkgs, ... }:

lib.mkIf host.isStilra {
  home.packages = [
    pkgs.monaspace.static
    flakePkgs.monaspace-argon-nf
  ];

  programs.alacritty = {
    enable = true;
    settings = {
      font = {
        normal.family = "Monaspace Argon NF";
        size = theme.terminal.fontSize;
      };
      window = {
        inherit (theme.terminal) opacity blur;
        padding = {
          x = 8;
          y = 8;
        };
      };
      colors = helpers.theme.alacrittyColors theme.terminal;
    };
  };
}
