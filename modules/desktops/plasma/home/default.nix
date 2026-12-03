{ ... }:

{
  imports = [
    ./workspace.nix
    ./panels.nix
    ./input.nix
    ./kwin.nix
    ./shortcuts.nix
    ./config.nix
    ./konsole.nix
    ./lookapp.nix
  ];

  programs.plasma = {
    enable = true;
    overrideConfig = true;
  };
}
