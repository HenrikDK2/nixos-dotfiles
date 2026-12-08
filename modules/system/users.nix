# Creates the settings.nix users and their Home Manager config.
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

      # Generating it slows every evaluation.
      manual.manpages.enable = false;
    })
    users;

  # Activate at boot only if the generation changed: spares the greeter wait and
  # keeps plasma-manager's run-once stamps from re-applying theme and panels.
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
