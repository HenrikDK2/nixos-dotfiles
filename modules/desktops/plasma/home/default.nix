{ lib, osConfig, ... }:

{
  imports = [
    ./workspace.nix
    ./display-fit.nix
    ./panels.nix
    ./input.nix
    ./kwin.nix
    ./shortcuts.nix
    ./config.nix
    ./konsole.nix
    ./lookapp.nix
  ];

  config = lib.mkIf (osConfig.dotfiles.desktop == "plasma") {
    programs.plasma = {
      enable = true;
      overrideConfig = true;
    };

    # Plasma's fallback session restore: the session starts empty
    # (startWithEmptySession), so there is nothing to restore.
    xdg.configFile."autostart/org.kde.plasma-fallback-session-restore.desktop".text =
      "[Desktop Entry]\nType=Application\nName=Plasma Session Restore\nHidden=true\n";
  };
}
