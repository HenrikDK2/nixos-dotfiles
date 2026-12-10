{ importAll, ... }:

{
  imports = importAll ./programs;

  home.stateVersion = "26.05";
  manual.manpages.enable = false;

  systemd.user.settings.Manager.DefaultTimeoutStopSec = "10s";

  xdg.configFile."autostart/xdg-user-dirs.desktop".text =
    "[Desktop Entry]\nType=Application\nName=User folders update\nHidden=true\n";
}
