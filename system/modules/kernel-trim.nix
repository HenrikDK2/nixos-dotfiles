{ config, pkgs, lib, ... }:

{
  # The CachyOS kernel runs THP=always with max_ptes_none=511: khugepaged then
  # collapses 2 MiB regions that are almost empty, and the underused-THP
  # shrinker never splits a mostly-zero huge page. 409 lets it give those back
  # under memory pressure. max_ptes_swap=0 keeps khugepaged from decompressing
  # pages out of zram just to build a huge page.
  systemd.services.thp-max-ptes =
    let
      d = "/sys/kernel/mm/transparent_hugepage/khugepaged";
    in
    {
      description = "Let the THP shrinker split mostly-empty huge pages";
      wantedBy = [ "multi-user.target" ];
      unitConfig.ConditionPathExists = "${d}/max_ptes_none";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.runtimeShell} -c 'echo 409 > ${d}/max_ptes_none; echo 0 > ${d}/max_ptes_swap'";
        # Back to the kernel defaults.
        ExecStop = "${pkgs.runtimeShell} -c 'echo 511 > ${d}/max_ptes_none; echo 64 > ${d}/max_ptes_swap'";
      };
    };

  # Without Bluetooth turned on, nothing needs the stack loaded for an
  # onboard or USB adapter.
  boot.blacklistedKernelModules =
    lib.optionals (!config.hardware.bluetooth.enable) [ "btusb" "bluetooth" ];
}
