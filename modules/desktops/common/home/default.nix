{ pkgs, ... }:

{
  imports = [
    ./autostart.nix
    ./cursor.nix
  ];

  home.packages = with pkgs; [
    wl-clipboard
    p7zip
    unrar
  ];
}
