{ config, pkgs, ... }:

{
  users.users.henrik = {
    isNormalUser = true;
    initialPassword = "1234";
    extraGroups = [ "networkmanager" "wheel" ];
  };

  # Activate at boot only when the generation changed, so login does not wait for it.
  systemd.services.home-manager-henrik.serviceConfig.ExecCondition =
    let gen = config.home-manager.users.henrik.home.activationPackage; in
    "${pkgs.writeShellScript "hm-generation-changed" ''
      [ "$(readlink -f "''${XDG_STATE_HOME:-$HOME/.local/state}/home-manager/gcroots/current-home" 2>/dev/null)" != ${gen} ]
    ''}";
}
