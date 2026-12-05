{ config, inputs, lib, osConfig, pkgs, ... }:

let
  isLaptop = osConfig.dotfiles.hardware.formFactor == "laptop";
  # Stilra launches configured apps itself. The common XDG entries also
  # serve the Plasma fallback session.
  autostart = lib.mapAttrs' (name: app: lib.nameValuePair "app ${name}" {
    delay = "${toString app.delay}s";
    start._words = [ "${pkgs.bash}/bin/bash" "-c" (
      lib.optionalString (isLaptop && app.onlyOnAC)
        "${pkgs.systemd}/bin/systemd-ac-power || exit 0; "
      + "exec ${app.exec}"
    ) ];
  }) config.dotfiles.autostart;
in

{
  imports = [ inputs.stilra.homeManagerModules.stilra ];

  config = lib.mkIf (osConfig.dotfiles.desktop == "stilra") {
    home.packages = [ pkgs.foot pkgs.lookapp-lto-x86_64-v3 ];

    programs.stilra = {
      enable = true;
      # All Stilra components are enabled by default by the upstream modules.
      settings = autostart // {
        output.scale =
          if osConfig.dotfiles.display.scale == null then 1.0 else osConfig.dotfiles.display.scale;
        keybinds."Super+Return" = "terminal";
        panel = {
          enabled = true;
          theme = "dark";
          dock = [ "foot" "firefox" "files" ];
        };
        wallpaper = {
          mode = "solid";
          color = "#1e1e2e";
        };
      };
    };
  };
}
