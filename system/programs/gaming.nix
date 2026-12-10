{ ... }:

{
  boot.kernelModules = [ "ntsync" ];

  hardware.steam-hardware.enable = true;

  hardware.graphics.enable32Bit = true;
  services.pipewire.alsa.support32Bit = true;

  environment.sessionVariables = {
    PROTON_ENABLE_WAYLAND = "1";
    PROTON_USE_WOW64 = "1";
    PROTON_DXVK_LOWLATENCY = "1";
    MESA_VK_WSI_PRESENT_MODE = "immediate";
  };
}
