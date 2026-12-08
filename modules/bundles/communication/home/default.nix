{ flakePkgs, user, lib, ... }:

{
  imports = [ ./thunderbird.nix ];

  config = lib.mkIf (user.has "communication") {
    home.packages = [ flakePkgs.discord ];

    dotfiles.autostart.discord = {
      name = "Discord";
      exec = "${flakePkgs.discord}/bin/discord";
      minimizedFlag = "--start-minimized";
      workspace = 2;
      tileSlot = 2;
    };
  };
}
