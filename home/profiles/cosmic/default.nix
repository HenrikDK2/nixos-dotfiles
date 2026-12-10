{ pkgs, ... }:

{
  imports = [ ../xdg-autostart.nix ];

  home.pointerCursor = {
    name = "Adwaita";
    package = pkgs.adwaita-icon-theme;
  };
}
