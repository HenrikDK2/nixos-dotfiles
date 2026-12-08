{ pkgs, config, flakePkgs, host, lib, ... }:

let
  # Hybrid laptops list two vendors; each block below applies independently.
  gpu = host.gpu;
  isDesktop = !host.isLaptop;
in
{
  config = lib.mkMerge [

    {
      hardware.graphics = {
        enable = true;
      };

      # At the 1 GB default a large non-Steam game evicts its own shaders.
      environment.sessionVariables.MESA_SHADER_CACHE_MAX_SIZE = "5G";

      # ARM SoC and WSL2 drivers never match on x86; skipping them saves ~8 ms
      # CPU per Vulkan process start.
      environment.sessionVariables.VK_LOADER_DRIVERS_DISABLE =
        "*asahi*,*broadcom*,*freedreno*,*panfrost*,*powervr*,*dzn*";
    }

    # NVIDIA
    (lib.mkIf (lib.elem "nvidia" gpu) {
      services.xserver.videoDrivers = [ "nvidia" ];
      hardware.graphics.extraPackages = with pkgs; [ nvidia-vaapi-driver ];

      boot.kernelModules = [
        "nvidia"
        "nvidia_modeset"
        "nvidia_uvm"
        "nvidia_drm"
        "i2c-nvidia_gpu"
      ];

      boot.kernelParams = [
        "nvidia.NVreg_EnableMSI=1"    # MSI interrupts
      ];

      # GPU access from Podman/Docker containers.
      hardware.nvidia-container-toolkit.enable = true;

      virtualisation.containers.containersConf.settings.engine.cdi_spec_dirs = [
        "/etc/cdi"
        "/var/run/cdi"
      ];

      # Open module for GTX 16xx/RTX 20xx+; older cards set nvidiaLegacy (580, closed).
      hardware.nvidia = {
        modesetting.enable = true;
        powerManagement.enable = false;
        powerManagement.finegrained = false;
        open = !config.dotfiles.hardware.nvidiaLegacy;
        nvidiaSettings = true;
        package = with config.boot.kernelPackages.nvidiaPackages;
          if config.dotfiles.hardware.nvidiaLegacy then legacy_580 else stable;
      };
    })

    # AMD
    (lib.mkIf (lib.elem "amd" gpu) {
      hardware.amdgpu.overdrive.enable = true;

      # Needs AVX2 (Haswell / Zen 1+).
      hardware.graphics.package = flakePkgs.mesa-x86_64-v3;

      boot.kernelParams = [
        "amdgpu.msi=1"                # MSI interrupts
      ];
    })

    # Desktops only: laptops keep GPU HDMI/DP audio for docks and TVs.
    (lib.mkIf (lib.elem "amd" gpu && isDesktop) {
      boot.kernelParams = [
        "amdgpu.audio=0"              # no HDMI/DP audio
      ];
    })

    # Intel: VA-API (iHD) for Broadwell and newer.
    (lib.mkIf (lib.elem "intel" gpu) {
      hardware.graphics.extraPackages = with pkgs; [ intel-media-driver ];
    })

    # LACT: GPU fan/clock/power control (AMD, NVIDIA).
    (lib.mkIf (lib.elem "amd" gpu || lib.elem "nvidia" gpu) {
      services.lact.enable = true;

      # Keeps the mostly idle daemon from holding freed memory in per-thread arenas.
      systemd.services.lactd.environment.MALLOC_ARENA_MAX = "2";
    })
  ];
}
