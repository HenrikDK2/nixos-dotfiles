{ pkgs, inputs, importAll, ... }:

{
  imports = [ inputs.plasma-manager.homeModules.plasma-manager ../xdg-autostart.nix ] ++ importAll ./settings;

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
