# Resource-aware Nix builds that prioritize desktop responsiveness.

readonly memory_high="70%"
readonly memory_max="85%"
readonly memory_swap="2G"
readonly memory_per_job=$((1536 * 1024 * 1024))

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

# Determine currently available memory.
available=0

while read -r key value _; do
  if [[ "$key" == "MemAvailable:" ]]; then
    available=$((value * 1024))
    break
  fi
done < /proc/meminfo

# Budget 80% of currently available memory for compilation.
memory_budget=$((available * 80 / 100))
memory_jobs=$((memory_budget / memory_per_job))

# Size independent build concurrency conservatively from available RAM.
# Do not divide per-build threads by the number of possible derivations:
# the dependency graph often has fewer runnable builds than max_jobs.
# The shared builds.slice enforces the actual CPU and memory ceilings.
parallelism=$cpu_budget
if (( memory_jobs < parallelism )); then
  parallelism=$memory_jobs
fi
if (( parallelism < 1 )); then
  parallelism=1
fi

# Budget roughly four estimated compiler slots per independent build.
# Allow any single build to use the whole CPU budget when others are idle.
max_jobs=$((parallelism / 4))
if (( max_jobs < 1 )); then
  max_jobs=1
fi
cores=$cpu_budget

readonly total reserved cpu_budget allowed_cpus parallelism max_jobs cores available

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

Commands:
  build   Run a resource-aware Nix build.
  switch  Rebuild NixOS with desktop-friendly resource limits.
  budget  Show the resource budget explicitly.
  help    Show this help.

Resource policy:
  - Reserve up to two logical CPUs for the system.
  - Scale independent builds according to available memory.
  - Let each build use idle CPUs within the shared CPU limit.
  - Prioritize interactive applications.
  - Throttle memory usage before excessive memory pressure.
EOF
}

show_limits() {
  printf '%s\n' \
    "nix-limited: Resource budget" \
    "  CPU threads:       $total" \
    "  Reserved threads:  $reserved" \
    "  Build threads:     $cpu_budget" \
    "  Allowed CPUs:      $allowed_cpus" \
    "  Parallel builds:   $max_jobs" \
    "  Cores per build:   $cores" \
    "  Shared CPU limit:  $cpu_budget logical CPUs" \
    "  Available RAM:     $((available / 1024 / 1024)) MiB" \
    "  Memory soft limit: $memory_high" \
    "  Memory hard limit: $memory_max" \
    "  Swap limit:        $memory_swap" \
    "  Scheduling:        background priority"
}

cmd_build() {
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

  # Resolve the rebuild executable before requesting elevation.
  local rebuild
  rebuild="$(command -v nixos-rebuild)"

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
    --flake "$HOME/nixos#nixos" \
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
