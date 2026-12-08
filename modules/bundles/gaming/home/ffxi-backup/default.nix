{ config, user, lib, pkgs, ... }:

let
  ffxi-backup = pkgs.writeShellApplication {
    name = "ffxi-backup";

    runtimeInputs = with pkgs; [
      p7zip
      coreutils
      gnugrep
      findutils
      gawk
    ];

    text = builtins.readFile ./script.sh;
  };
in
{
  config = lib.mkIf (user.has "gaming") {
    home.packages = [
      ffxi-backup
    ];
  };
}
