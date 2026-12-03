{ config, pkgs, lib, ... }:

{
  # The CachyOS kernel runs THP=always with max_ptes_none=511: khugepaged then
  # collapses 2 MiB regions that are almost empty, and the underused-THP
  # shrinker never splits a mostly-zero huge page. 409 lets it give those back
  # under memory pressure. max_ptes_swap=0 keeps khugepaged from decompressing
  # pages out of zram just to build a huge page. defrag=0 makes khugepaged
  # build huge pages only from free 2 MiB blocks, without reclaiming into zram
  # or compacting memory first; it collapses less when memory is fragmented.
  systemd.services.thp-max-ptes =
    let
      d = "/sys/kernel/mm/transparent_hugepage/khugepaged";
    in
    {
      description = "khugepaged: splittable huge pages, no reclaim or zram swap-in";
      wantedBy = [ "multi-user.target" ];
      unitConfig.ConditionPathExists = "${d}/max_ptes_none";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.runtimeShell} -c 'echo 409 > ${d}/max_ptes_none; echo 0 > ${d}/max_ptes_swap; echo 0 > ${d}/defrag'";
        # Back to the kernel defaults.
        ExecStop = "${pkgs.runtimeShell} -c 'echo 511 > ${d}/max_ptes_none; echo 64 > ${d}/max_ptes_swap; echo 1 > ${d}/defrag'";
      };
    };

  # Without Bluetooth turned on, nothing needs the stack loaded for an
  # onboard or USB adapter.
  boot.blacklistedKernelModules =
    lib.optionals (!config.hardware.bluetooth.enable) [ "btusb" "bluetooth" ];
}
