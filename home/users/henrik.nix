{ config, helpers, lib, pkgs, ... }:

let
  username = "henrik";

  gitUsername = "HenrikDK2";
  gitEmail = "30632653+HenrikDK2@users.noreply.github.com";
in
{
  users.users.${username} = {
    isNormalUser = true;
    initialPassword = "1234";

    extraGroups = [
      "networkmanager"
      "wheel"
    ];
  };

  # Activate at boot only when the generation changed (HM writes this gcroot
  # last). Home files are persistent symlinks, so a plain reboot needs nothing;
  # skipping keeps the greeter from waiting, nix-daemon unstarted, and
  # plasma-manager's run-once stamps, so login doesn't re-apply theme and panels.
  systemd.services."home-manager-${username}".serviceConfig.ExecCondition =
    let gen = config.home-manager.users.${username}.home.activationPackage; in
    "${pkgs.writeShellScript "hm-generation-changed" ''
      [ "$(readlink -f "''${XDG_STATE_HOME:-$HOME/.local/state}/home-manager/gcroots/current-home" 2>/dev/null)" != ${gen} ]
    ''}";

  home-manager.extraSpecialArgs = {
    inherit gitUsername gitEmail;
  };

  home-manager.users.${username} = {
    home.stateVersion = "26.05";

    # `man home-configuration.nix`; generating it slows every evaluation.
    manual.manpages.enable = false;

    imports = lib.flatten [
      (helpers.importAll ../modules)
      (helpers.importAll ../programs)
    ];
  };
}
