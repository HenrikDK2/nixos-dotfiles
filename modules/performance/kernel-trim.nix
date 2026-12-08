{ config, pkgs, lib, ... }:

{
  # CachyOS's 511 makes near-empty huge pages unsplittable; 409 lets the shrinker reclaim
  # them. max_ptes_swap/defrag=0: khugepaged never swaps in from zram or compacts.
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

  # Don't load the Bluetooth stack when Bluetooth is off.
  boot.blacklistedKernelModules =
    lib.optionals (!config.hardware.bluetooth.enable) [ "btusb" "bluetooth" ];
}
