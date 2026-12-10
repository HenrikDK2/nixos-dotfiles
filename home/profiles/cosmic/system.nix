{ lib, config, ... }:

lib.mkIf (lib.elem "cosmic" config.profiles) {
  systemd.services.gameboost.environment.GAMEBOOST_DESKTOP = "cosmic";

  services.desktopManager.cosmic.enable = true;
  services.displayManager.cosmic-greeter.enable = true;

  services = {
    system76-scheduler.enable = false;

    avahi.enable = false;

    acpid.enable = false;

    geoclue2.enable = false;

  };

  systemd.user.services.gcr-ssh-agent.wantedBy = lib.mkForce [ ];
}
