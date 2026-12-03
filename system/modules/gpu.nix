{ pkgs, config, lib, ... }:

let
  # "nvidia" or "amd"
  variant = "amd";
in
{
  config = lib.mkMerge [

    # Shared graphics configuration
    {
      hardware.graphics = {
        enable = true;
        enable32Bit = true;
      };

      # The per-user Mesa shader cache is shared by the desktop, Faugus/umu
      # games and Minecraft (Steam games get their own per-game cache, which
      # Steam already sizes at 5G). At the 1 GB default a large game evicts
      # its own shaders and compiles them again. Costs disk only; applies at
      # the next login.
      environment.sessionVariables.MESA_SHADER_CACHE_MAX_SIZE = "5G";
    }

    # NVIDIA variant
    (lib.mkIf (variant == "nvidia") {
      services.xserver.videoDrivers = [ "nvidia" ];
      hardware.graphics.extraPackages = with pkgs; [ nvidia-vaapi-driver ];

      boot.kernelModules = [
        "nvidia"
        "nvidia_modeset"
        "nvidia_uvm"
        "nvidia_drm"
        "i2c-nvidia_gpu"
      ];

      hardware.nvidia-container-toolkit.enable = true;

      # Podman CDI configuration
      virtualisation.containers.containersConf.settings.engine.cdi_spec_dirs = [
        "/etc/cdi"
        "/var/run/cdi"
      ];

      hardware.nvidia = {
        modesetting.enable = true;
        powerManagement.enable = false;
        powerManagement.finegrained = false;
        open = false;
        nvidiaSettings = true;
        package = config.boot.kernelPackages.nvidiaPackages.stable;
      };
    })

    # AMD variant
    (lib.mkIf (variant == "amd") {
      hardware.amdgpu.overdrive.enable = true;
      hardware.graphics.package = pkgs.mesa-x86_64-v3;
    })
  ];
}
