# Creates the users listed in settings.nix, with their Home Manager config.
# The Home Manager modules themselves (modules/**/home) are shared by every
# user through home-manager.sharedModules in flake.nix, and switch features
# on from each user's bundles.
{ config, lib, pkgs, ... }:

let
  users = config.dotfiles.users;
in
{
  users.users = lib.mapAttrs
    (_: u: {
      isNormalUser = true;
      initialPassword = u.initialPassword;
      extraGroups = u.groups;
    })
    users;

  home-manager.users = lib.mapAttrs
    (_: u: {
      home.stateVersion = u.homeStateVersion;

      # `man home-configuration.nix`; generating it slows every evaluation.
      manual.manpages.enable = false;
    })
    users;

  # Activate at boot only when the generation changed (HM writes this gcroot
  # last). Home files are persistent symlinks, so a plain reboot needs nothing;
  # skipping keeps the greeter from waiting, nix-daemon unstarted, and
  # plasma-manager's run-once stamps, so login doesn't re-apply theme and panels.
  systemd.services = lib.mapAttrs'
    (name: _: lib.nameValuePair "home-manager-${name}" {
      serviceConfig.ExecCondition =
        let gen = config.home-manager.users.${name}.home.activationPackage; in
        "${pkgs.writeShellScript "hm-generation-changed" ''
          [ "$(readlink -f "''${XDG_STATE_HOME:-$HOME/.local/state}/home-manager/gcroots/current-home" 2>/dev/null)" != ${gen} ]
        ''}";
    })
    users;
}
