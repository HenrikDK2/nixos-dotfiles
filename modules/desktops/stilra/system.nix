{ config, inputs, lib, pkgs, ... }:

{
  imports = [ inputs.stilra.nixosModules.stilra ];

  config = lib.mkIf (config.dotfiles.desktop == "stilra") {
    programs.stilra.enable = true;
    # Stilra's own greetd login screen. If it ever fails to start, log in
    # on a text console (Ctrl+Alt+F2) and set this to false to return to SDDM.
    services.stilra.greeter.enable = true;

    services.desktopManager.plasma6 = {
      # Keep the Plasma Wayland session available in the greeter.
      enable = true;
      enableQt5Integration = false;
    };

    services.displayManager = {
      defaultSession = "stilra";
      # SDDM honors defaultSession and lists both Wayland sessions.
      # Enabling Stilra's greetd greeter takes over both sessions.
      sddm = lib.mkIf (!(config.services.stilra.greeter.enable or false)) {
        enable = true;
        wayland.enable = true;
        settings.Users.RememberLastSession = false;
      };
    };

    # Stilra registers its own portal config. Preserve Plasma's as well, since
    # the Plasma module adds it with mkDefault.
    xdg.portal.configPackages = lib.mkAfter [ pkgs.kdePackages.plasma-workspace ];
  };
}
