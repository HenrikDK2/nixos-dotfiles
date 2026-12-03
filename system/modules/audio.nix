{ config, lib, ... }:

{
  services = {
    pulseaudio.enable = false;

    pipewire = {
      enable = true;

      alsa = {
        enable = true;
        support32Bit = true;
      };

      pulse.enable = true;

      # No cameras through libcamera (USB webcams use V4L2 and still work), no
      # ALSA MIDI, and no Bluetooth monitor while Bluetooth is off; turning it
      # on brings the monitor back.
      wireplumber.extraConfig."90-trim-monitors"."wireplumber.profiles".main = {
        "monitor.libcamera" = "disabled";
        "monitor.alsa-midi" = "disabled";
      }
      // lib.optionalAttrs (!config.hardware.bluetooth.enable) {
        "hardware.bluetooth" = "disabled";
      };

      # The X11 bell module is an Xwayland client of its own, and there's no
      # jackdbus to watch for.
      extraConfig.pipewire."90-trim"."context.properties" = {
        "module.x11.bell" = false;
        "module.jackdbus-detect" = false;
      };
    };
  };

  security.rtkit.enable = true;
}
