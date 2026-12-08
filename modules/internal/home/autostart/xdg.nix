# dotfiles.autostart as XDG autostart entries (Plasma, COSMIC).
{ config, helpers, host, lib, pkgs, ... }:

let
  # Delay and autostart-after=panel let the tray appear before apps minimise to it.
  desktopEntry = e: ''
    [Desktop Entry]
    Type=Application
    Name=${e.name}
    Exec=${pkgs.bash}/bin/bash -c "${pkgs.coreutils}/bin/sleep ${toString e.delay}; exec ${helpers.autostartCommand host e}"
  '' + lib.optionalString host.isPlasma ''
    X-KDE-autostart-after=panel
  '';

  entries = lib.mapAttrs' (key: e:
    lib.nameValuePair "autostart/${key}.desktop" { text = desktopEntry e; })
    config.dotfiles.autostart;

  # Laptops: skip onlyOnAC apps on battery (checked at login only).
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

  xdg.configFile = entries // lib.optionalAttrs host.isLaptop acOnly;
}
