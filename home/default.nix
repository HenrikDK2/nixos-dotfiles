{ ... }:

{
  imports = [
    ./programs/cursor.nix
    ./programs/development.nix
    ./programs/discord.nix
    ./programs/fastfetch
    ./programs/firefox.nix
    ./programs/gaming
    ./programs/git.nix
    ./programs/media
    ./programs/micro
    ./programs/qbittorrent
    ./programs/thunderbird.nix
    ./programs/utilities.nix
  ];

  home.stateVersion = "26.05";
  manual.manpages.enable = false;

  systemd.user.settings.Manager.DefaultTimeoutStopSec = "10s";

  xdg.configFile."autostart/xdg-user-dirs.desktop".text =
    "[Desktop Entry]\nType=Application\nName=User folders update\nHidden=true\n";
}
