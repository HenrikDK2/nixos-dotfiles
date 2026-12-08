{ config, lib, ... }:

{
  config = lib.mkIf config.dotfiles.features.gaming.enable {
    boot.kernelModules = [ "ntsync" ];

    # udev rules for Steam controllers and VR devices.
    hardware.steam-hardware.enable = true;

    # Steam and most Proton/Wine games are 32-bit.
    hardware.graphics.enable32Bit = true;
    services.pipewire.alsa.support32Bit = true;

    environment.sessionVariables = {
      PROTON_ENABLE_WAYLAND = "1";

      # WoW64: 32-bit Windows apps run through 64-bit Wine.
      PROTON_USE_WOW64 = "1";
    };
  };
}
