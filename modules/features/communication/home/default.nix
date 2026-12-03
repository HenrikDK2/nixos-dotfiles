{ pkgs, ... }:

{
  imports = [ ./thunderbird.nix ];

  home.packages = with pkgs; [
    discord
  ];
}
