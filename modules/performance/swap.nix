{ ... }:

{
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };

  boot.kernelParams = [ "zswap.enabled=0" ];

  boot.kernel.sysctl."vm.swappiness" = 150;

  systemd.oomd.enable = false;
}
