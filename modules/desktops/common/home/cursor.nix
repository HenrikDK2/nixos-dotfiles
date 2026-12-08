{ flakePkgs, pkgs, host, ... }:

{
  # Fallback for apps with no theme; the desktop sets the real cursor. Plasma omits
  # the XCURSOR_* vars this sets, as KWin would prefer them over System Settings.
  home.pointerCursor = {
    enable = true;

    # Sunity: the dark theme Stilra packages.
    name = if host.isStilra then "Sunity-cursors" else "Adwaita";
    package =
      if host.isStilra
      then flakePkgs.sunity-cursors
      else pkgs.adwaita-icon-theme;
    size = 24;

    x11 = {
      enable = true;
      defaultCursor = "left_ptr";
      size = 24;
    };

    gtk.enable = true;
  };
}
