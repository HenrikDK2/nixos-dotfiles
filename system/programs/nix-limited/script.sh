# Resource-aware Nix builds that prioritize desktop responsiveness.

# Estimate compiler slots using 1 GiB each; the daemon slice enforces
# the actual shared memory limit, including concurrent derivations.
readonly memory_per_job=$((1024 * 1024 * 1024))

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

# Budget both derivation-level and compiler-level parallelism. Keep
# several compiler slots per derivation, allow independent derivations
# to run concurrently, and do not multiply the CPU/memory budget.
parallelism=$cpu_budget
if (( memory_jobs < parallelism )); then
  parallelism=$memory_jobs
fi
if (( parallelism < 1 )); then
  parallelism=1
fi

max_jobs=$((parallelism / 6))
if (( max_jobs < 1 )); then
  max_jobs=1
elif (( max_jobs > 4 )); then
  max_jobs=4
fi
cores=$((parallelism / max_jobs))

readonly total reserved cpu_budget allowed_cpus parallelism max_jobs cores available

usage() {
  cat <<'EOF'
Usage: nix-limited <build|switch|budget> [args...]

Commands:
  build   Run a resource-aware Nix build.
  switch  Rebuild NixOS with desktop-friendly resource limits.
  budget  Show the estimated build budget explicitly.
  help    Show this help.

Resource policy:
  - Reserve one logical CPU for the system.
  - Scale concurrent derivations and compiler threads according to memory.
  - Share the system build slice and its resource limits.
  - Keep normal build output; show budget details only on request.
EOF
}

show_limits() {
  printf '%s\n' \
    "nix-limited: Estimated resource budget" \
    "  CPU threads:       $total" \
    "  Reserved threads:  $reserved" \
    "  Build threads:     $cpu_budget" \
    "  Allowed CPUs:      $allowed_cpus" \
    "  Parallel builds:   $max_jobs" \
    "  Cores per build:   $cores" \
    "  Compiler slots:    $((max_jobs * cores))" \
    "  Available RAM:     $((available / 1024 / 1024)) MiB"
}

cmd_build() {
  # The daemon (not this client) performs the builds in builds.slice.
  exec nix --store daemon build \
    --max-jobs "$max_jobs" \
    --cores "$cores" \
    "$@"
}

cmd_switch() {
  # Resolve the rebuild executable before entering sudo.
  local rebuild
  rebuild="$(command -v nixos-rebuild)"

  # Inherit the daemon slice policy; do not overwrite runtime properties.
  exec sudo systemd-run --quiet --scope \
    --slice=builds.slice \
    --description="Resource-aware NixOS rebuild" \
    -- \
    env NIX_REMOTE=daemon \
    "$rebuild" switch \
    --impure \
    --no-reexec \
    --flake "$HOME/nixos#nixos" \
    --max-jobs "$max_jobs" \
    --cores "$cores" \
    "$@"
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
