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

# Reserve one logical CPU for the system whenever possible.
reserved=0

if (( total > 1 )); then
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

# Scale compilation parallelism according to CPU and memory.
cores=$cpu_budget

if (( memory_jobs < cores )); then
  cores=$memory_jobs
fi

if (( cores < 1 )); then
  cores=1
fi

readonly total reserved cpu_budget allowed_cpus cores available

# Kernel-enforced resource constraints.
properties=(
  "CPUQuota=infinity"
  "AllowedCPUs=$allowed_cpus"
  "CPUWeight=10"
  "MemoryHigh=$memory_high"
  "MemoryMax=$memory_max"
  "MemorySwapMax=$memory_swap"
  "IOWeight=10"
)

limits=(--scope)

for property in "${properties[@]}"; do
  limits+=("--property=$property")
done

usage() {
  cat <<'EOF'
Usage: nix-limited <build|switch> [args...]

Commands:
  build   Run a resource-aware Nix build.
  switch  Rebuild NixOS with desktop-friendly resource limits.
  help    Show this help.

Resource policy:
  - Reserve one logical CPU for the system.
  - Scale compilation jobs according to available memory.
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
    "  Compilation jobs:  $cores" \
    "  Available RAM:     $((available / 1024 / 1024)) MiB" \
    "  Memory soft limit: $memory_high" \
    "  Memory hard limit: $memory_max" \
    "  Swap limit:        $memory_swap" \
    "  Scheduling:        background priority"
}

cmd_build() {
  show_limits

  exec systemd-run --user \
    "${limits[@]}" \
    --description="Resource-aware Nix build" \
    -- \
    nice -n 10 ionice -c 3 \
    nix --store daemon build \
    "$@" \
    --max-jobs 1 \
    --cores "$cores"
}

cmd_switch() {
  show_limits

  # Resolve the rebuild executable before entering sudo.
  local rebuild
  rebuild="$(command -v nixos-rebuild)"

  # Ensure daemon-side limits are active before building.
  sudo systemctl set-property --runtime \
    builds.slice \
    "${properties[@]}"

  # Place the rebuild inside the same slice as the Nix daemon.
  exec sudo systemd-run \
    "${limits[@]}" \
    --slice=builds.slice \
    --description="Resource-aware NixOS rebuild" \
    -- \
    env NIX_REMOTE=daemon \
    nice -n 10 ionice -c 3 \
    "$rebuild" switch \
    --impure \
    --no-reexec \
    --flake "$HOME/nixos#nixos" \
    "$@" \
    --max-jobs 1 \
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
