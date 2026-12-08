{ config, host, user, lib, pkgs, ... }:

{
  imports = [ ./thunderbird.nix ];

  config = lib.mkIf (user.has "communication") {
    home.packages = with pkgs; [
      discord
    ];

    dotfiles.autostart.discord = {
      name = "Discord";
      exec = "${pkgs.discord}/bin/discord"
        + lib.optionalString (!host.isStilra) " --start-minimized";
    };
  };
}
