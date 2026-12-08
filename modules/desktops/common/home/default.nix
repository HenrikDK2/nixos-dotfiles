{ flakePkgs, pkgs, ... }:

{
  imports = [
    ./autostart.nix
    ./cursor.nix
  ];

  home.packages = with pkgs; [
    wl-clipboard
    p7zip
    # Binary only: half the compile time (packages/unrar.nix).
    flakePkgs.unrar
  ];
}
