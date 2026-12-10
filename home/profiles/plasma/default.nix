{ pkgs, inputs, ... }:

{
  imports = [
    inputs.plasma-manager.homeModules.plasma-manager
    ./workspace.nix
    ./display-fit.nix
    ./panels.nix
    ./input.nix
    ./kwin.nix
    ./shortcuts.nix
    ./config.nix
    ./konsole.nix
    ./lookapp.nix
    ../xdg-autostart.nix
  ];

  home.pointerCursor = {
    name = "Adwaita";
    package = pkgs.adwaita-icon-theme;
  };

  programs.plasma = {
    enable = true;
    overrideConfig = true;
  };

  xdg.configFile."autostart/org.kde.plasma-fallback-session-restore.desktop".text =
    "[Desktop Entry]\nType=Application\nName=Plasma Session Restore\nHidden=true\n";
}
