{ config, flakePkgs, user, lib, pkgs, ... }:

{
  imports = [
    ./steam.nix
    ./faugus.nix
    ./ffxi_backup
  ];

  config = lib.mkIf (user.has "gaming") {
    home.packages = with pkgs; [
      gamescope
      flakePkgs.proton-cachyos-x86_64-v3
      protontricks
      protonplus

      lsfg-vk
      lsfg-vk-ui
    ];
  };
}
