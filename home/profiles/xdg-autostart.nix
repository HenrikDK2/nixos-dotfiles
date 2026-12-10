{ config, pkgs, ... }:

let
  entry = name: command: {
    text = ''
      [Desktop Entry]
      Type=Application
      Name=${name}
      Exec=${pkgs.bash}/bin/bash -c "${pkgs.coreutils}/bin/sleep 3; exec ${command}"
      X-KDE-autostart-after=panel
    '';
  };
in
{
  xdg.autostart.enable = true;

  xdg.configFile = {
    "autostart/thunderbird.desktop" = entry "Thunderbird" "${config.programs.thunderbird.finalPackage}/bin/thunderbird";
    "autostart/discord.desktop" = entry "Discord" "${pkgs.discord}/bin/discord --start-minimized";
    "autostart/steam.desktop" = entry "Steam" "${pkgs.steam}/bin/steam -silent >/dev/null 2>&1";
  };

  programs.thunderbird.policies.ExtensionSettings."farahats9@yahoo.com" = {
    install_url = "https://addons.thunderbird.net/thunderbird/downloads/latest/simple-startup-minimizer/latest.xpi";
    installation_mode = "force_installed";
  };
}
