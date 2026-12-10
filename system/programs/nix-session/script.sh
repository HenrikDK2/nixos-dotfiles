# nix-session: build flake packages and expose their executables on PATH
# until reboot or full logout, without modifying persistent configuration.

readonly dir="${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR is not set}/nix-session"
readonly apps="$dir/apps"
readonly bin="$dir/bin"

shopt -s nullglob

usage() {
  cat <<'EOF'
Usage: nix-session <command> [args]

Temporarily build and expose flake packages on PATH.
Builds target 50% of available CPU cores.

Commands:
  add [flake-ref] [build args...]  Build and expose a package (default: .)
  list                            List session packages
  remove <key|flake-ref> [...]     Remove packages
  clear                           Clear the entire session
  help                            Show this help

Aliases:
  ls  -> list
  rm  -> remove

Examples:
  nix-session add
  nix-session add .#myapp -L
  nix-session add github:owner/repo
  nix-session remove .
EOF
}

info() {
  printf 'nix-session: %s\n' "$*"
}

warn() {
  printf 'nix-session: %s\n' "$*" >&2
}

# Use half of the available logical CPUs, with a minimum of one.
build_cores() {
  local cores
  cores="$(nproc)"
  printf '%d\n' "$((cores > 1 ? cores / 2 : 1))"
}

# Normalize local references while preserving flake attributes.
normalize_ref() {
  local ref="$1"
  local base="${ref%%#*}"
  local frag=""

  if [[ "$ref" == *"#"* ]]; then
    frag="#${ref#*#}"
  fi

  case "$base" in
    "" | . | .. | ./* | ../* | /*)
      base="$(realpath -- "${base:-.}")" || return 1
      ;;
    path:*)
      base="$(realpath -- "${base#path:}")" || return 1
      base="path:$base"
      ;;
  esac

  printf '%s%s\n' "$base" "$frag"
}

key_of() {
  local hash
  hash="$(printf '%s' "$1" | sha1sum)" || return 1
  printf '%s\n' "${hash:0:12}"
}

resolve_key() {
  local arg="$1"
  local norm key

  if [[ "$arg" =~ ^[0-9a-f]{12}$ && -d "$apps/$arg" ]]; then
    printf '%s\n' "$arg"
    return
  fi

  norm="$(normalize_ref "$arg")" || return 1
  key="$(key_of "$norm")" || return 1

  if [[ -d "$apps/$key" ]]; then
    printf '%s\n' "$key"
    return
  fi

  warn "Package not found: $arg"
  return 1
}

# Find executables currently owned by an entry.
entry_links() {
  local entry="$apps/$1"
  local link target

  for link in "$bin"/*; do
    [[ -L "$link" ]] || continue

    target="$(readlink -- "$link")" || continue

    if [[ "$target" == "$entry/"* ]]; then
      printf '%s\0' "$link"
    fi
  done
}

unlink_entry() {
  local link

  while IFS= read -r -d '' link; do
    rm -f -- "$link"
  done < <(entry_links "$1")
}

linked_bins() {
  local link
  local names=()

  while IFS= read -r -d '' link; do
    names+=("${link##*/}")
  done < <(entry_links "$1")

  printf '%s\n' "${names[*]}"
}

cmd_add() {
  local ref="."
  local norm key entry cores total
  local exe name old target
  local linked=()

  if [[ $# -gt 0 && "$1" != -* ]]; then
    ref="$1"
    shift
  fi

  norm="$(normalize_ref "$ref")" || return 1
  key="$(key_of "$norm")" || return 1
  entry="$apps/$key"

  cores="$(build_cores)"
  total="$(nproc)"

  mkdir -p -- "$entry" "$bin"

  info "Building $norm"
  info "CPU budget: $cores/$total logical cores"

  # One derivation at a time, using half the available CPU cores.
  # The output link also registers a temporary GC root.
  if ! nix build "$norm" "$@" \
    --max-jobs 1 \
    --cores "$cores" \
    --out-link "$entry/result"; then

    # Preserve previously successful builds.
    if [[ ! -e "$entry/result" ]]; then
      rm -rf -- "$entry"
    fi

    warn "Build failed: $norm"
    return 1
  fi

  printf '%s\n' "$norm" > "$entry/ref"

  # Remove stale executable links before exposing the new build.
  unlink_entry "$key"

  for exe in "$entry/result/bin"/*; do
    [[ -f "$exe" && -x "$exe" ]] || continue

    name="${exe##*/}"
    target="$bin/$name"

    if [[ -L "$target" ]]; then
      old="$(readlink -- "$target")"

      if [[ "$old" == "$apps/"*"/result/bin/"* ]]; then
        old="$(cat -- "${old%/result/bin/*}/ref" 2>/dev/null || printf '%s' "$old")"
      fi

      if [[ "$old" != "$norm" ]]; then
        warn "'$name' now comes from $norm (was $old)"
      fi
    elif [[ -e "$target" ]]; then
      warn "Skipping '$name': destination is not a symlink"
      continue
    fi

    ln -sfnT -- "$exe" "$target"
    linked+=("$name")
  done

  info "Added $norm ($key)"
  printf '  Store: %s\n' "$(readlink -- "$entry/result")"

  if (( ${#linked[@]} > 0 )); then
    printf '  PATH:  %s\n' "${linked[*]}"
  else
    info "No executable files found in bin/"
  fi

  if [[ ":$PATH:" != *":$bin:"* ]]; then
    warn "Open a new terminal to access session executables."
  fi
}

cmd_list() {
  local entry key ref result names
  local entries=("$apps"/*/)

  if (( ${#entries[@]} == 0 )); then
    info "No packages in this session."
    return
  fi

  for entry in "${entries[@]}"; do
    entry="${entry%/}"
    key="${entry##*/}"

    ref="$(cat -- "$entry/ref" 2>/dev/null || printf '?')"
    result="$(readlink -- "$entry/result" 2>/dev/null || printf '(no build)')"
    names="$(linked_bins "$key")"

    printf '%s  %s\n' "$key" "$ref"
    printf '  Store: %s\n' "$result"
    printf '  PATH:  %s\n' "${names:-(none)}"
  done
}

cmd_remove() {
  local arg key ref
  local status=0

  if (( $# == 0 )); then
    warn "Usage: nix-session remove <key|flake-ref> [...]"
    return 1
  fi

  for arg in "$@"; do
    if ! key="$(resolve_key "$arg")"; then
      status=1
      continue
    fi

    ref="$(cat -- "$apps/$key/ref" 2>/dev/null || printf '%s' "$key")"

    unlink_entry "$key"
    rm -rf -- "${apps:?}/$key"

    info "Removed $ref"
  done

  return "$status"
}

cmd_clear() {
  rm -rf -- "${dir:?}"
  info "Session cleared."
}

main() {
  local command="${1:-help}"

  if (( $# > 0 )); then
    shift
  fi

  case "$command" in
    add)           cmd_add "$@" ;;
    list | ls)     cmd_list ;;
    remove | rm)   cmd_remove "$@" ;;
    clear)         cmd_clear ;;
    help | -h | --help) usage ;;
    *)
      warn "Unknown command: $command"
      usage >&2
      return 1
      ;;
  esac
}

main "$@"
