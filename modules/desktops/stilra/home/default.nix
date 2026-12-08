# Per-user Stilra config; autostart apps come from internal/modules/home/autostart/stilra.nix.
{ inputs, host, lib, ... }:

{
  imports = [
    inputs.stilra.homeManagerModules.stilra
    ./session.nix
    ./panel.nix
    ./wallpaper.nix
    ./terminal.nix
  ];

  config = lib.mkIf host.isStilra {
    programs.stilra.enable = true;

    # Record Stilra performance traces from login (dumped with stilra-profile).
    home.sessionVariables.STILRA_PROFILE = "1";
  };
}
