{ config, pkgs, ... }:

let
  nix-cache-miss = pkgs.writeShellApplication {
    name = "nix-cache-miss";

    runtimeInputs = [
      config.nix.package
      pkgs.coreutils
      pkgs.findutils
      pkgs.gawk
      pkgs.jq
    ];

    runtimeEnv = {
      NIX_CACHE_MISS_FLAKE = config.host.flakeDir;
      NIX_CACHE_MISS_HOST = config.host.name;
    };

    text = builtins.readFile ./script.sh;
  };
in
{
  environment.systemPackages = [ nix-cache-miss ];

  system.build.nix-cache-miss = nix-cache-miss;
}
