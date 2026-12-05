{ inputs, osConfig, pkgs, ... }:

let
  stilra = osConfig.dotfiles.desktop == "stilra";
in
{
  # A fallback for apps that find no theme (the "default" icon theme); the
  # desktop sets the real cursor. On Plasma that comes from System Settings
  # (kcminputrc): KWin reads it, and Plasma passes it to XWayland and GTK
  # apps. The XCURSOR_THEME/XCURSOR_SIZE this module puts in
  # hm-session-vars.sh are left out of the Plasma session on purpose: KWin
  # prefers them over kcminputrc, so the System Settings cursor would be
  # ignored at every login.
  home.pointerCursor = {
    enable = true;

    # Stilra uses the dark Sunity theme it packages; other desktops keep Adwaita.
    name = if stilra then "Sunity-cursors" else "Adwaita";
    package =
      if stilra
      then inputs.stilra.packages.${pkgs.stdenv.hostPlatform.system}.sunity-cursors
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
