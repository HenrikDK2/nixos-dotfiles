{ ... }:

{
  # Compress cold pages instead of OOM-killing when a game outgrows RAM.
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };

  # CachyOS enables zswap; in front of zram it compresses pages twice.
  boot.kernelParams = [ "zswap.enabled=0" ];

  # CachyOS's zram value: compress cold memory before dropping page cache.
  boot.kernel.sysctl."vm.swappiness" = 150;

  # No cgroup sets ManagedOOM*, so oomd would only wake every second for nothing.
  systemd.oomd.enable = false;
}
