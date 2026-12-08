{ host, theme, lib, ... }:

lib.mkIf host.isStilra {
  # The wallpaper collection shared with Plasma. Stilra crops each image to
  # the monitor.
  programs.stilra.settings.wallpaper = {
    path = "${theme.wallpapers}";
    mode = "fill";
    color = "#1e1e2e";
    interval = "20m";
    order = "random";
    transition = "fade";
  };
}
