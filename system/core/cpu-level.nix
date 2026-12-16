{ pkgs, ... }:

let
  # The kernel, Mesa and other packages are built for x86-64-v3: refuse to
  # switch to them on a CPU that would crash with illegal instructions.
  check-x86-64-v3 = pkgs.writeShellApplication {
    name = "check-x86-64-v3";
    # Pre-switch checks run with an empty PATH: bring every tool the script calls.
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      cpuinfo="''${1:-/proc/cpuinfo}"
      read -r -a flags < <(grep -m1 '^flags' "$cpuinfo" | cut -d: -f2) || true

      if (( ''${#flags[@]} == 0 )); then
        echo "Could not read CPU flags from $cpuinfo." >&2
        exit 1
      fi

      missing=()
      for flag in avx2 bmi2 fma movbe; do
        [[ " ''${flags[*]} " == *" $flag "* ]] || missing+=("$flag")
      done

      if (( ''${#missing[@]} > 0 )); then
        echo "This CPU is not x86-64-v3 (missing: ''${missing[*]})." >&2
        echo "This configuration only supports x86-64-v3 CPUs (Intel Haswell, AMD Zen 1 or newer)." >&2
        exit 1
      fi
    '';
  };
in
{
  system.preSwitchChecks.x86-64-v3 = "${pkgs.lib.getExe check-x86-64-v3}";

  system.build.check-x86-64-v3 = check-x86-64-v3;
}
