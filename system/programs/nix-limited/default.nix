{ config, pkgs, ... }:

let
  nix-limited = pkgs.writeShellApplication {
    name = "nix-limited";

    runtimeInputs = [
      config.nix.package
      pkgs.coreutils
      pkgs.systemd
      pkgs.util-linux
      pkgs.gnugrep
    ];

    text = builtins.readFile ./script.sh;
  };
in
{
  environment.systemPackages = [ nix-limited ];
}
