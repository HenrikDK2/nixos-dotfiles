{ flakePkgs, pkgs, ... }:

{
  imports = [ ./cursor.nix ];

  # No xdg-user-dirs-update at login; deleted folders stay deleted.
  xdg.configFile."autostart/xdg-user-dirs.desktop".text =
    "[Desktop Entry]\nType=Application\nName=User folders update\nHidden=true\n";

  home.packages = with pkgs; [
    wl-clipboard
    p7zip
    # Binary only: half the compile time (internal/packages/unrar.nix).
    flakePkgs.unrar
  ];
}
