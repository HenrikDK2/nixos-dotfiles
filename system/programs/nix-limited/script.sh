# Resource-aware Nix builds that prioritize desktop responsiveness.

readonly flake="@flake@"
readonly host="@host@"
readonly stilra_input="nixos-x86-64-v3-repo/stilra"
readonly stilra_repo="github:HenrikDK2/Stilra"

readonly memory_high="70%"
readonly memory_max="85%"
readonly memory_swap="2G"

# Detect online logical CPUs.
mapfile -t cpus < <(
  lscpu --online --parse=CPU | grep -v '^#'
)

total="${#cpus[@]}"

if (( total == 0 )); then
  echo "nix-limited: Unable to detect online CPUs" >&2
  exit 1
fi

# Reserve up to two logical CPUs, leaving at least one for builds.
reserved=0

if (( total > 2 )); then
  reserved=2
elif (( total > 1 )); then
  reserved=1
fi

build_cpus=("${cpus[@]:reserved}")
cpu_budget="${#build_cpus[@]}"
allowed_cpus="$(IFS=,; echo "${build_cpus[*]}")"

# Recalculate at launch. /proc/meminfo reports KiB.
available=0
ram=0
while read -r key value _; do
  case "$key" in
    MemTotal:) ram=$((value * 1024)) ;;
    MemAvailable:) available=$((value * 1024)) ;;
  esac
done < /proc/meminfo

# Leave a quarter of RAM available and stay below builds.slice MemoryHigh.
# These are scheduling estimates, not hard limits on individual compilers.
reserve_mib=$((ram / 1024 / 1024 / 4))
budget_mib=$((available / 1024 / 1024 - reserve_mib))
ceiling_mib=$((ram * 60 / 100 / 1024 / 1024))
if (( budget_mib > ceiling_mib )); then budget_mib=$ceiling_mib; fi

# Estimate 1.5 GiB per worker. Fall back to one if memory data is missing.
workers=$((budget_mib / 1536))
if (( workers < 1 )); then workers=1; fi
if (( workers > cpu_budget )); then workers=$cpu_budget; fi

# Favor two builds from four workers, adding jobs on larger machines.
# Round down so jobs * cores never exceeds the shared budget.
max_jobs=1
if (( workers >= 4 )); then
  max_jobs=$(( (workers + 5) / 6 ))
  if (( max_jobs < 2 )); then max_jobs=2; fi
fi
cores=$((workers / max_jobs))

readonly total reserved cpu_budget allowed_cpus max_jobs cores available

# Kernel-enforced resource constraints.
properties=(
  "CPUQuota="
  "AllowedCPUs=$allowed_cpus"
  "CPUWeight=10"
  "MemoryHigh=$memory_high"
  "MemoryMax=$memory_max"
  "MemorySwapMax=$memory_swap"
  "IOWeight=10"
)

limits=(--quiet --scope)

for property in "${properties[@]}"; do
  limits+=("--property=$property")
done

usage() {
  cat <<'EOF'
Usage: nix-limited <build|switch|budget> [args...]
       nix-limited switch [dev|staging|main] [args...]

Commands:
  build   Run a resource-aware Nix build.
  switch  Rebuild NixOS with desktop-friendly resource limits.
          An optional Stilra branch (dev, staging or main) builds that
          branch instead of the pinned flake.lock; the lock is not changed.
  budget  Show the resource budget explicitly.
  help    Show this help.

Resource policy:
  - Reserve up to two logical CPUs for the system.
  - Size parallel builds using online CPUs, total RAM and available RAM.
  - Prioritize interactive applications.
  - Throttle memory usage before excessive memory pressure.
EOF
}

show_limits() {
  printf '%s\n' \
    "nix-limited: Resource budget" \
    "  CPU threads:       $total" \
    "  Reserved threads:  $reserved" \
    "  Worker target:     $((max_jobs * cores))" \
    "  Allowed CPUs:      $allowed_cpus" \
    "  Parallel builds:   $max_jobs" \
    "  Cores per build:   $cores" \
    "  Shared CPU limit:  $cpu_budget logical CPUs" \
    "  Total RAM:         $((ram / 1024 / 1024)) MiB" \
    "  RAM reserve goal:  $reserve_mib MiB" \
    "  Available RAM:     $((available / 1024 / 1024)) MiB" \
    "  Memory soft limit: $memory_high" \
    "  Memory hard limit: $memory_max" \
    "  Swap limit:        $memory_swap" \
    "  Scheduling:        background priority"
}

# Advisory: warn about derivations no binary cache has, then build anyway.
cache_preflight() {
  nix-cache-miss --local --warn-only "$@" || true
}

cmd_build() {
  # The trailing "." is only used when no installable was given, as in nix build.
  cache_preflight "$@" .

  exec systemd-run --user \
    "${limits[@]}" \
    --description="Resource-aware Nix build" \
    -- \
    nice -n 10 ionice -c 3 \
    nix --store daemon build \
    "$@" \
    --max-jobs "$max_jobs" \
    --cores "$cores"
}

cmd_switch() {
  if (( EUID == 0 )); then
    echo "nix-limited: Run switch as your normal user, without sudo." >&2
    return 1
  fi

  # An optional leading branch builds Stilra from it without touching
  # flake.lock.
  if (( $# > 0 )); then
    case "$1" in
      dev | staging | main)
        set -- --override-input "$stilra_input" \
          "$stilra_repo/$1" --refresh "${@:2}"
        ;;
      -*) ;;
      *)
        printf 'nix-limited: Unknown Stilra branch: %s\n' "$1" >&2
        echo "Usage: nix-switch [dev|staging|main] [args...]" >&2
        return 1
        ;;
    esac
  fi

  # Resolve the rebuild executable before requesting elevation.
  local rebuild
  rebuild="$(command -v nixos-rebuild)"

  cache_preflight --flake "$flake" --host "$host" "$@"

  # Ensure daemon-side limits are active before building.
  sudo systemctl set-property --runtime \
    builds.slice \
    "${properties[@]}"

  # Keep the evaluator and Git-backed flake access unprivileged.
  # The Nix daemon still builds in builds.slice; elevate only deployment.
  exec systemd-run --user \
    "${limits[@]}" \
    --description="Resource-aware NixOS rebuild" \
    -- \
    env NIX_REMOTE=daemon \
    nice -n 10 ionice -c 3 \
    "$rebuild" switch --sudo \
    --impure \
    --no-reexec \
    --flake "$flake#$host" \
    "$@" \
    --max-jobs "$max_jobs" \
    --cores "$cores"
}

main() {
  local command="${1:-help}"

  if (( $# > 0 )); then
    shift
  fi

  case "$command" in
    build)
      cmd_build "$@"
      ;;
    switch)
      cmd_switch "$@"
      ;;
    budget)
      show_limits
      ;;
    help | -h | --help)
      usage
      ;;
    *)
      printf 'nix-limited: Unknown command: %s\n' \
        "$command" >&2
      usage >&2
      return 1
      ;;
  esac
}

main "$@"
