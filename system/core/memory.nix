{ pkgs, ... }:

let
  khugepaged = "/sys/kernel/mm/transparent_hugepage/khugepaged";
  minTtl = "/sys/kernel/mm/lru_gen/min_ttl_ms";
in
{
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };

  boot.kernelParams = [ "zswap.enabled=0" ];
  boot.kernel.sysctl."vm.swappiness" = 150;
  systemd.oomd.enable = false;

  systemd.services.thp-max-ptes = {
    description = "khugepaged: splittable huge pages, no reclaim or zram swap-in";
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionPathExists = "${khugepaged}/max_ptes_none";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.runtimeShell} -c 'echo 409 > ${khugepaged}/max_ptes_none; echo 0 > ${khugepaged}/max_ptes_swap; echo 0 > ${khugepaged}/defrag'";
      ExecStop = "${pkgs.runtimeShell} -c 'echo 511 > ${khugepaged}/max_ptes_none; echo 64 > ${khugepaged}/max_ptes_swap; echo 1 > ${khugepaged}/defrag'";
    };
  };

  # Keeps the last second of the working set from being evicted: under memory
  # pressure the OOM killer ends a process instead of the desktop stalling.
  systemd.services.mglru-min-ttl = {
    description = "MGLRU working-set protection";
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionPathExists = minTtl;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.runtimeShell} -c 'echo 1000 > ${minTtl}'";
      ExecStop = "${pkgs.runtimeShell} -c 'echo 0 > ${minTtl}'";
    };
  };
}
