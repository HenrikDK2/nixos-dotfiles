{ pkgs, ... }:

let
  minTtlPath = "/sys/kernel/mm/lru_gen/min_ttl_ms";
in
{
  environment.sessionVariables = {
    MESA_VK_WSI_PRESENT_MODE = "immediate";

    PROTON_DXVK_LOWLATENCY = "1";
  };

  # Keeps the last second of the working set from being evicted: under memory
  # pressure the OOM killer ends a process instead of the desktop stalling.
  systemd.services.mglru-min-ttl = {
    description = "MGLRU working-set protection";
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionPathExists = minTtlPath;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.runtimeShell} -c 'echo 1000 > ${minTtlPath}'";
      ExecStop = "${pkgs.runtimeShell} -c 'echo 0 > ${minTtlPath}'";
    };
  };
}
