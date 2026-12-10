{ config, lib, pkgs, ... }:

{
  imports = [
    ./steam.nix
    ./faugus.nix
    ./ffxi-backup
  ];

  home.packages = with pkgs; [
    gamescope
    proton-cachyos-x86_64-v3
    protontricks
    protonplus

    lsfg-vk
    lsfg-vk-ui
  ];
}
