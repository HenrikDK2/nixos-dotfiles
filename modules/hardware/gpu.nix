{ pkgs, config, lib, ... }:

let
  # Detected vendors; hybrid laptops list two (e.g. [ "intel" "nvidia" ]),
  # and each vendor's block below applies on its own.
  gpu = config.dotfiles.hardware.gpu;
  isDesktop = config.dotfiles.hardware.formFactor == "desktop";
in
{
  config = lib.mkMerge [

    # Shared graphics configuration
    {
      hardware.graphics = {
        enable = true;
      };

      # The per-user Mesa shader cache is shared by the desktop, Faugus/umu
      # games and Minecraft (Steam games get their own per-game cache, which
      # Steam already sizes at 5G). At the 1 GB default a large game evicts
      # its own shaders and compiles them again. Costs disk only; applies at
      # the next login.
      environment.sessionVariables.MESA_SHADER_CACHE_MAX_SIZE = "5G";

      # Mesa ships 13 Vulkan drivers, and every vkCreateInstance (each game,
      # Zed, GTK4 apps, Steam's shader workers) loads and initializes all of
      # them. These six are for ARM SoCs (Apple, Raspberry Pi, Qualcomm,
      # Mali, PowerVR Rogue) and WSL2 (dzn), and find no device on an x86
      # PC; skipping them saves ~8 ms CPU per Vulkan process start. Matched
      # on the manifest file name (64- and 32-bit), so it also works inside
      # Steam's pressure-vessel; a VK_LOADER_DRIVERS_DISABLE set by hand
      # replaces this list.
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
        "nvidia.NVreg_EnableMSI=1"    # Enable MSI interrupts for NVIDIA drivers; may improve GPU interrupt performance/stability
      ];

      # GPU access from containers. Only useful with Podman/Docker containers
      # that need the GPU; kept on so they work without extra setup.
      hardware.nvidia-container-toolkit.enable = true;

      # Podman CDI configuration
      virtualisation.containers.containersConf.settings.engine.cdi_spec_dirs = [
        "/etc/cdi"
        "/var/run/cdi"
      ];

      # The open kernel module for GTX 16xx/RTX 20xx and newer (required for
      # RTX 50xx); older cards need the 580 legacy driver, closed module
      # (dotfiles.hardware.nvidiaLegacy, pinned in settings.nix).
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

      # Mesa built for x86-64-v3: needs a CPU with AVX2 (Haswell / Zen 1 and newer).
      hardware.graphics.package = pkgs.mesa-x86_64-v3;

      boot.kernelParams = [
        "amdgpu.msi=1"                # Enable Message Signaled Interrupts (MSI) for AMD GPUs; can improve interrupt handling/stability
      ];
    })

    # AMD desktops only: laptops keep HDMI/DisplayPort audio from the GPU
    # (docks, TVs).
    (lib.mkIf (lib.elem "amd" gpu && isDesktop) {
      boot.kernelParams = [
        "amdgpu.audio=0"              # Disable AMD GPU HDMI/DisplayPort audio support
      ];
    })

    # Intel. The i915/xe kernel drivers and Mesa's iris/ANV need nothing
    # extra; this adds VA-API video decode/encode for Broadwell (Gen8) and
    # newer, the iHD driver libva picks by itself.
    (lib.mkIf (lib.elem "intel" gpu) {
      hardware.graphics.extraPackages = with pkgs; [ intel-media-driver ];
    })

    # LACT: GPU monitoring, fan curves, clocks and power limits, for AMD and
    # NVIDIA cards (not Intel).
    (lib.mkIf (lib.elem "amd" gpu || lib.elem "nvidia" gpu) {
      services.lact.enable = true;

      # lactd is in systemd.packages, so this becomes a drop-in by itself.
      # At most 2 glibc malloc arenas (default: 8 per core), so the mostly
      # idle daemon doesn't hold freed memory in per-thread arenas.
      systemd.services.lactd.environment.MALLOC_ARENA_MAX = "2";
    })
  ];
}
