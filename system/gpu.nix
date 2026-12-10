{ pkgs, ... }:

{
  hardware.graphics = {
    enable = true;
    package = pkgs.mesa-x86_64-v3;
  };

  hardware.amdgpu.overdrive.enable = true;

  boot.kernelParams = [
    "amdgpu.msi=1"
    "amdgpu.audio=0"
  ];

  environment.sessionVariables.MESA_SHADER_CACHE_MAX_SIZE = "5G";

  environment.sessionVariables.VK_LOADER_DRIVERS_DISABLE =
    "*asahi*,*broadcom*,*freedreno*,*panfrost*,*powervr*,*dzn*";

  services.lact.enable = true;
  systemd.services.lactd.environment.MALLOC_ARENA_MAX = "2";
}
