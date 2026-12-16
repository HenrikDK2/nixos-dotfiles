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
      config.system.build.nix-cache-miss
    ];

    text = builtins.replaceStrings
      [ "@flake@" "@host@" ]
      [ config.host.flakeDir config.host.name ]
      (builtins.readFile ./script.sh);
  };
in
{
  environment.systemPackages = [ nix-limited ];
}
