{ config, lib, pkgs, ... }:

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
  config = lib.mkIf (lib.elem "gaming" config.dotfiles.bundles) {
    home.packages = [
      ffxi-backup
    ];
  };
}
