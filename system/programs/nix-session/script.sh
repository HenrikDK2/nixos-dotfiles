cmd_add() {
  local ref="."
  local norm key entry
  local exe name old target
  local linked=()

  if [[ $# -gt 0 && "$1" != -* ]]; then
    ref="$1"
    shift
  fi

  norm="$(normalize_ref "$ref")" || return 1
  key="$(key_of "$norm")" || return 1
  entry="$apps/$key"

  mkdir -p -- "$entry" "$bin"

  info "Building $norm"

  # Apply shared CPU and memory limits.
  # The output link also registers a temporary GC root.
  if ! nix-limited build "$norm" "$@" \
    --out-link "$entry/result"; then

    if [[ ! -e "$entry/result" ]]; then
      rm -rf -- "$entry"
    fi

    warn "Build failed: $norm"
    return 1
  fi

  printf '%s\n' "$norm" > "$entry/ref"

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
