{ config, lib, ... }:

{
  config = lib.mkIf config.dotfiles.features.gaming.enable {
    boot.kernelModules = [ "ntsync" ];

    # Add udev rules for steam devices
    hardware.steam-hardware.enable = true;

    # Steam and most Proton/Wine games are 32-bit.
    hardware.graphics.enable32Bit = true;
    services.pipewire.alsa.support32Bit = true;

    environment.sessionVariables = {
      # Enable native Wayland support in Proton where supported.
      PROTON_ENABLE_WAYLAND = "1";

      # Enable Proton's WoW64 mode (64-bit and 32-bit Windows applications).
      PROTON_USE_WOW64 = "1";
    };
  };
}
