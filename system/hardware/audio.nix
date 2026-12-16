{ config, lib, ... }:

{
  services = {
    pulseaudio.enable = false;

    pipewire = {
      enable = true;

      alsa.enable = true;

      pulse.enable = true;

      wireplumber.extraConfig."90-trim-monitors"."wireplumber.profiles".main = {
        "monitor.libcamera" = "disabled";
        "monitor.alsa-midi" = "disabled";
      } // lib.optionalAttrs (!config.host.bluetooth) {
        "hardware.bluetooth" = "disabled";
      };

      extraConfig.pipewire."90-trim"."context.properties" = {
        "module.x11.bell" = false;
        "module.jackdbus-detect" = false;
      };
    };
  };

  systemd.user.services.pipewire-pulse.environment.GLIBC_TUNABLES =
    "glibc.malloc.mmap_threshold=1048576";

  security.rtkit.enable = true;
}
