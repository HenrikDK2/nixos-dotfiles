{ pkgs, ... }:

{
  nix.settings = {
    max-jobs = 1;
    cores = 0;
  };

  nix.daemonCPUSchedPolicy = "batch";
  nix.daemonIOSchedClass = "idle";

  # Prioritize desktop responsiveness without a fixed CPU quota.
  systemd.slices.builds.sliceConfig = {
    CPUAccounting = true;
    CPUQuota = "infinity";
    CPUWeight = 10;

    MemoryAccounting = true;
    MemoryHigh = "70%";
    MemoryMax = "85%";
    MemorySwapMax = "2G";

    IOAccounting = true;
    IOWeight = 10;
  };

  # Reserve one online logical CPU for the system.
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
        CPUQuota=infinity \
        AllowedCPUs="$allowed"

      echo "Nix build CPUs: $allowed"
    '';
  };

  systemd.services.nix-daemon = {
    requires = [ "nix-build-cpus.service" ];
    after = [ "nix-build-cpus.service" ];

    serviceConfig = {
      Slice = "builds.slice";
      Nice = 10;
    };
  };
}
