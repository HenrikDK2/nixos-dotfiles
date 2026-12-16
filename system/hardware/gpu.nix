{ config, lib, pkgs, ... }:

let
  has = gpu: lib.elem gpu config.host.gpus;
in
lib.mkMerge [
  {
    hardware.graphics = {
      enable = true;
      package = pkgs.mesa-x86_64-v3;
    };

    environment.sessionVariables.MESA_SHADER_CACHE_MAX_SIZE = "5G";

    environment.sessionVariables.VK_LOADER_DRIVERS_DISABLE =
      "*asahi*,*broadcom*,*freedreno*,*panfrost*,*powervr*,*dzn*";
  }

  (lib.mkIf (has "amd") {
    hardware.amdgpu.overdrive.enable = true;

    boot.kernelParams = [
      "amdgpu.msi=1"
      "amdgpu.audio=0"
    ];

    services.lact.enable = true;
    systemd.services.lactd.environment.MALLOC_ARENA_MAX = "2";
  })

  (lib.mkIf (has "intel") {
    hardware.graphics.extraPackages = [ pkgs.intel-media-driver ];
  })

  # The open kernel module is built against the CachyOS kernel, so it is
  # compiled locally unless a cache provides it for this exact kernel.
  (lib.mkIf (has "nvidia") {
    services.xserver.videoDrivers = [ "nvidia" ];
    hardware.nvidia = {
      open = true;
      modesetting.enable = true;
    };
  })
]
