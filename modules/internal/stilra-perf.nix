# The only overlay left: the pinned Stilra profiler (stilra-profile) still
# looks up perf in linuxPackages. Delete this file once Stilra uses pkgs.perf
# directly (nix/packages.nix in the Stilra repo).
{ host, lib, ... }:

{
  config = lib.mkIf host.isStilra {
    nixpkgs.overlays = [
      (final: prev: {
        linuxPackages = prev.linuxPackages // { inherit (final) perf; };
      })
    ];
  };
}
