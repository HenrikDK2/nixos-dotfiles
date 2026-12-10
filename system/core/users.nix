{ config, lib, pkgs, ... }:

{
  # Activate Home Manager at boot only when the generation changed, so login does not wait for it.
  systemd.services = lib.mapAttrs'
    (name: user: lib.nameValuePair "home-manager-${name}" {
      serviceConfig.ExecCondition = "${pkgs.writeShellScript "hm-generation-changed" ''
        [ "$(readlink -f "''${XDG_STATE_HOME:-$HOME/.local/state}/home-manager/gcroots/current-home" 2>/dev/null)" != ${user.home.activationPackage} ]
      ''}";
    })
    config.home-manager.users;
}
