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

  # pipewire-pulse gives every stream a 4 MiB buffer. Once the first is freed,
  # glibc raises its mmap threshold above 4 MiB, so later buffers come from
  # the heap, get zeroed in full and stay allocated after their streams close.
  # A fixed 1 MiB threshold keeps them in mmap, returned on close.
  # pipewire-pulse starts no other programs, so this reaches nothing else.
  # (NixOS already writes a drop-in for this unit; this adds one line to it.)
  systemd.user.services.pipewire-pulse.environment.GLIBC_TUNABLES =
    "glibc.malloc.mmap_threshold=1048576";

  security.rtkit.enable = true;
}
