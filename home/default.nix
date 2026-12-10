{ ... }:

{
  imports = [
    ./cursor.nix
    ./development.nix
    ./discord.nix
    ./fastfetch
    ./firefox.nix
    ./gaming
    ./git.nix
    ./media
    ./micro
    ./packages.nix
    ./qbittorrent
    ./stilra.nix
    ./systemd.nix
    ./thunderbird.nix
  ];

  home.stateVersion = "26.05";
  manual.manpages.enable = false;
}
