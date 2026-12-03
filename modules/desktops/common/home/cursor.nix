{ pkgs, ... }:

{
  # Plasma sets the cursor itself from System Settings (kcminputrc): KWin
  # reads it, and Plasma passes it to XWayland and GTK apps. The
  # XCURSOR_THEME/XCURSOR_SIZE this module puts in hm-session-vars.sh are
  # left out of the session on purpose: KWin prefers them over kcminputrc,
  # so the System Settings cursor would be ignored at every login. This is a
  # fallback for apps that find no theme (the "default" icon theme).
  home.pointerCursor = {
    enable = true;

    name = "Adwaita";
    package = pkgs.adwaita-icon-theme;
    size = 24;

    x11 = {
      enable = true;
      defaultCursor = "left_ptr";
      size = 24;
    };

    gtk.enable = true;
  };
}
