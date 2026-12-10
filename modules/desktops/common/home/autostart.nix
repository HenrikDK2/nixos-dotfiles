# Renders dotfiles.autostart (declared in modules/home/default.nix) as XDG
# autostart entries for Plasma and COSMIC. Stilra uses its own app blocks.
{ config, lib, osConfig, pkgs, ... }:

let
  isPlasma = osConfig.dotfiles.desktop == "plasma";
  isLaptop = osConfig.dotfiles.hardware.formFactor == "laptop";

  # The delay and Plasma's autostart-after=panel give the tray time to
  # appear, so apps that minimise to it find it there.
  desktopEntry = e: ''
    [Desktop Entry]
    Type=Application
    Name=${e.name}
    Exec=${pkgs.bash}/bin/bash -c "${pkgs.coreutils}/bin/sleep ${toString e.delay}; exec ${e.exec}"
  '' + lib.optionalString isPlasma ''
    X-KDE-autostart-after=panel
  '';

  entries = lib.mapAttrs' (key: e:
    lib.nameValuePair "autostart/${key}.desktop" { text = desktopEntry e; })
    config.dotfiles.autostart;

  # Laptops: skip the onlyOnAC apps when logging in on battery. Checked only
  # at login; plugging in later doesn't start them. systemd-xdg-autostart-
  # generator runs each entry as app-<key>@autostart.service.
  acOnly = lib.mapAttrs' (key: _:
    lib.nameValuePair "systemd/user/app-${key}@autostart.service.d/ac.conf" {
      text = ''
        [Unit]
        ConditionACPower=true
      '';
    })
    (lib.filterAttrs (_: e: e.onlyOnAC) config.dotfiles.autostart);
in
{
  xdg.autostart.enable = true;

  xdg.configFile = entries // lib.optionalAttrs isLaptop acOnly // {
    # xdg-user-dirs-update at every login: the folders already exist. Deleted
    # ones are no longer recreated.
    "autostart/xdg-user-dirs.desktop".text =
      "[Desktop Entry]\nType=Application\nName=User folders update\nHidden=true\n";
  };
}
