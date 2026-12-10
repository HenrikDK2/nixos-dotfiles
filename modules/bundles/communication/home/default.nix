{ config, lib, osConfig, pkgs, ... }:

{
  imports = [ ./thunderbird.nix ];

  config = lib.mkIf (lib.elem "communication" config.dotfiles.bundles) {
    home.packages = with pkgs; [
      discord
    ];

    dotfiles.autostart.discord = {
      name = "Discord";
      exec = "${pkgs.discord}/bin/discord"
        + lib.optionalString (osConfig.dotfiles.desktop != "stilra") " --start-minimized";
    };
  };
}
