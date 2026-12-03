{ config, helpers, lib, pkgs, ... }:

{
  xdg.autostart.enable = true;

  xdg.configFile = {
    # stdout/stderr to /dev/null: Steam prints constantly and keeps its own
    # logs in ~/.local/share/Steam/logs, so the journal copy is just writes.
    "autostart/steam.desktop".text = ''
      [Desktop Entry]
      Type=Application
      Name=Steam
      Exec=${pkgs.bash}/bin/bash -c "${pkgs.coreutils}/bin/sleep 3; exec ${pkgs.steam}/bin/steam -silent >/dev/null 2>&1"
      X-KDE-autostart-after=panel
    '';

    "autostart/discord.desktop".text = ''
      [Desktop Entry]
      Type=Application
      Name=Discord
      Exec=${pkgs.bash}/bin/bash -c "${pkgs.coreutils}/bin/sleep 3; exec ${pkgs.discord}/bin/discord --start-minimized"
      X-KDE-autostart-after=panel
    '';

    # finalPackage, not pkgs.thunderbird: only it carries the policies from
    # programs/communication/thunderbird.nix (telemetry off, startup minimizer).
    "autostart/thunderbird.desktop".text = ''
      [Desktop Entry]
      Type=Application
      Name=Thunderbird
      Exec=${pkgs.bash}/bin/bash -c "${pkgs.coreutils}/bin/sleep 3; exec ${config.programs.thunderbird.finalPackage}/bin/thunderbird"
      X-KDE-autostart-after=panel
    '';

    # Plasma's fallback session restore: the session starts empty
    # (startWithEmptySession), so there is nothing to restore.
    "autostart/org.kde.plasma-fallback-session-restore.desktop".text =
      "[Desktop Entry]\nType=Application\nName=Plasma Session Restore\nHidden=true\n";

    # xdg-user-dirs-update at every login: the folders already exist. Deleted
    # ones are no longer recreated.
    "autostart/xdg-user-dirs.desktop".text =
      "[Desktop Entry]\nType=Application\nName=User folders update\nHidden=true\n";

    # Laptops: don't start Steam when logging in on battery. Checked only at
    # login; plugging in later doesn't start it.
    "systemd/user/app-steam@autostart.service.d/ac.conf" = lib.mkIf helpers.isLaptop {
      text = ''
        [Unit]
        ConditionACPower=true
      '';
    };
  };
}
