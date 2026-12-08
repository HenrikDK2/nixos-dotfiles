{ config, flakePkgs, host, user, lib, ... }:

{
  imports = [ ./thunderbird.nix ];

  config = lib.mkIf (user.has "communication") {
    home.packages = [ flakePkgs.discord ];

    dotfiles.autostart.discord = {
      name = "Discord";
      exec = "${flakePkgs.discord}/bin/discord"
        + lib.optionalString (!host.isStilra) " --start-minimized";
    };
  };
}
