{ config, lib, ... }:

{
  services = {
    pulseaudio.enable = false;

    pipewire = {
      enable = true;

      alsa.enable = true;

      pulse.enable = true;

      # USB webcams use V4L2, not libcamera. Bluetooth monitor follows bluetooth.enable.
      wireplumber.extraConfig."90-trim-monitors"."wireplumber.profiles".main = {
        "monitor.libcamera" = "disabled";
        "monitor.alsa-midi" = "disabled";
      }
      // lib.optionalAttrs (!config.hardware.bluetooth.enable) {
        "hardware.bluetooth" = "disabled";
      };

      # The X11 bell is its own Xwayland client; no jackdbus here.
      extraConfig.pipewire."90-trim"."context.properties" = {
        "module.x11.bell" = false;
        "module.jackdbus-detect" = false;
      };
    };
  };

  # Keeps the 4 MiB per-stream buffers in mmap so they're freed on close; glibc's
  # dynamic threshold would move them to the heap, where they stay allocated.
  systemd.user.services.pipewire-pulse.environment.GLIBC_TUNABLES =
    "glibc.malloc.mmap_threshold=1048576";

  security.rtkit.enable = true;
}
