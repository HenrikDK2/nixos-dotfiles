{ pkgs, ... }:

{
  nix.settings = {
    # Conservative defaults for direct nix commands and unattended upgrades.
    # nix-limited selects a CPU/memory-aware budget for interactive builds.
    max-jobs = 2;
    cores = 6;
  };

  nix.daemonCPUSchedPolicy = "other";
  nix.daemonIOSchedClass = "best-effort";

  systemd.slices.builds.sliceConfig = {
    CPUAccounting = true;
    CPUQuota = "";
    # CPU affinity reserves a logical CPU; no artificial quota or starvation.
    CPUWeight = 100;

    MemoryAccounting = true;
    MemoryHigh = "70%";
    MemoryMax = "85%";
    MemorySwapMax = "2G";

    IOAccounting = true;
    IOWeight = 100;
  };

  # Reserve one logical CPU for desktop responsiveness.
  systemd.services.nix-build-cpus = {
    description = "Reserve a CPU for desktop responsiveness";

    wantedBy = [ "multi-user.target" ];
    before = [ "nix-daemon.service" ];
    requires = [ "builds.slice" ];
    after = [ "builds.slice" ];

    path = [
      pkgs.util-linux
      pkgs.gnugrep
      pkgs.systemd
    ];

    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };

    script = ''
      mapfile -t cpus < <(
        lscpu --online --parse=CPU | grep -v '^#'
      )

      if (( ''${#cpus[@]} == 0 )); then
        echo "Unable to detect online CPUs" >&2
        exit 1
      fi

      if (( ''${#cpus[@]} > 1 )); then
        cpus=("''${cpus[@]:1}")
      fi

      allowed="$(IFS=,; echo "''${cpus[*]}")"

      systemctl set-property --runtime builds.slice \
        CPUQuota= \
        AllowedCPUs="$allowed"

      echo "Nix build CPUs: $allowed"
    '';
  };

  systemd.services.nix-daemon = {
    wants = [ "nix-build-cpus.service" ];
    after = [ "nix-build-cpus.service" ];

    serviceConfig = {
      Slice = "builds.slice";
    };
  };
}
