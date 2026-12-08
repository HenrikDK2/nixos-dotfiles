# stilra-profile looks up perf in linuxPackages. Delete once Stilra uses pkgs.perf.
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
