# Shared resource limits for Nix builds and system rebuilds.

readonly cpu_percent=50
readonly memory_high="50%"
readonly memory_max="75%"

total="$(nproc)"
cores=$((total * cpu_percent / 100))
quota=$((total * cpu_percent))

# Never request zero build cores.
if (( cores < 1 )); then
  cores=1
fi

readonly total cores quota

limits=(
  --scope
  --property="CPUQuota=$quota%"
  --property=CPUQuotaPeriodSec=10ms
  --property=CPUWeight=20
  --property="MemoryHigh=$memory_high"
  --property="MemoryMax=$memory_max"
  --property=MemorySwapMax=0
  --property=IOWeight=20
)

usage() {
  printf '%s\n' \
    "Usage: nix-limited <build|switch> [args...]" \
    "" \
    "  build   Run a resource-limited Nix build." \
    "  switch  Rebuild NixOS with resource limits."
}

show_limits() {
  printf '%s\n' \
    "nix-limited: CPU quota: $cpu_percent%" \
    "nix-limited: Build cores: $cores/$total" \
    "nix-limited: Memory soft limit: $memory_high" \
    "nix-limited: Memory hard limit: $memory_max"
}

cmd_build() {
  show_limits

  exec systemd-run --user \
    "${limits[@]}" \
    --description="Resource-limited Nix build" \
    -- \
    nix build "$@" \
    --max-jobs 1 \
    --cores "$cores"
}

cmd_switch() {
  show_limits

  # Update daemon-side limits before compilation begins.
  sudo systemctl set-property --runtime builds.slice \
    "CPUQuota=$quota%" \
    CPUQuotaPeriodSec=10ms \
    CPUWeight=20 \
    "MemoryHigh=$memory_high" \
    "MemoryMax=$memory_max" \
    MemorySwapMax=0 \
    IOWeight=20

  exec sudo systemd-run \
    "${limits[@]}" \
    --slice=builds.slice \
    --description="Resource-limited NixOS rebuild" \
    -- \
    nixos-rebuild switch \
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
    build)  cmd_build "$@" ;;
    switch) cmd_switch "$@" ;;
    help | -h | --help) usage ;;
    *)
      printf 'nix-limited: Unknown command: %s\n' "$command" >&2
      usage >&2
      return 1
      ;;
  esac
}

main "$@"
