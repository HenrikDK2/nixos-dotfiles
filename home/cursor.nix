{ inputs, pkgs, ... }:

{
  home.pointerCursor = {
    enable = true;
    name = "Sunity-cursors";
    package = inputs.stilra.packages.${pkgs.stdenv.hostPlatform.system}.sunity-cursors;
    size = 24;

    x11 = {
      enable = true;
      defaultCursor = "left_ptr";
      size = 24;
    };

    gtk.enable = true;
  };
}
