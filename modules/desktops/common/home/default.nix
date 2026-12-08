{ flakePkgs, pkgs, ... }:

{
  imports = [ ./cursor.nix ];

  # xdg-user-dirs-update at every login: the folders already exist. Deleted
  # ones are no longer recreated.
  xdg.configFile."autostart/xdg-user-dirs.desktop".text =
    "[Desktop Entry]\nType=Application\nName=User folders update\nHidden=true\n";

  home.packages = with pkgs; [
    wl-clipboard
    p7zip
    # Binary only: half the compile time (packages/unrar.nix).
    flakePkgs.unrar
  ];
}
