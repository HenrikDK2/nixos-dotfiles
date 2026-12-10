{ config, pkgs, lib, ... }:

{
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
        ExecStop = "${pkgs.runtimeShell} -c 'echo 511 > ${d}/max_ptes_none; echo 64 > ${d}/max_ptes_swap; echo 1 > ${d}/defrag'";
      };
    };

  boot.blacklistedKernelModules = [ "btusb" "bluetooth" ];
}
