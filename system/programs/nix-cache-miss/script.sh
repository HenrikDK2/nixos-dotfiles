# nix-cache-miss: list the derivations a build would compile locally because
# no binary cache has them. Glue derivations (unit files, etc, wrappers,
# symlink farms) are always built locally and are not reported.

readonly default_flake="${NIX_CACHE_MISS_FLAKE:-.}"
readonly default_host="${NIX_CACHE_MISS_HOST:-nixos}"

# Non-trivial derivations that are allowed to build locally. Each needs a
# reason; keep this list short. Matched against the derivation name.
# Everything redistributable is pushed by the dotfiles CI instead
# (system/core/cache.nix).
readonly exceptions=(
  # Not redistributable: never pushed to the public cache.
  '^discord-unwrapped-[0-9]'
  # CC-BY-NC-ND-4.0, not redistributable: compiled locally (C++).
  '^lsfg-vk-(ui-)?[0-9]'
)

# A derivation is non-trivial when its builder gets a compiler: the C stdenv
# (stdenvNoCC is "stdenv-linux-no-cc") or a compiler/build tool as a direct
# input. Derivations marked preferLocalBuild or allowSubstitutes = false
# (runCommandLocal, writeText, symlinkJoin, ...) and fixed-output fetches
# are trivial.
# shellcheck disable=SC2016 # jq program, not shell
readonly classify='
  def compiler: test("^[a-z0-9]{32}-(stdenv-linux|(gcc|clang)-wrapper-[0-9][^-]*|rustc(-wrapper)?-[0-9][^-]*|cargo-[0-9][^-]*|go-[0-9][^-]*|ghc-[0-9][^-]*|zig-[0-9][^-]*|cmake-[0-9][^-]*|meson-[0-9][^-]*)\\.drv$");
  def flag($v): ($v | tostring) as $s | $s == "1" or $s == "true";
  (.derivations // .) | to_entries[]
  | .value as $d
  | (($d.env // {}) + ($d.structuredAttrs // {})) as $e
  | select(flag($e.preferLocalBuild // false) | not)
  | select((($e.allowSubstitutes // true) | tostring) as $s | $s != "" and $s != "false")
  | select([$d.outputs[] | has("hash") or has("method")] | any | not)
  | [($d.inputs.drvs // $d.inputDrvs // {}) | keys[] | select(compiler) | sub("^[a-z0-9]{32}-"; "") | sub("\\.drv$"; "")] as $why
  | select($why != [])
  | "\(.key | sub("^(/nix/store/)?"; "/nix/store/"))\t\($d.name)\t\($why | join(","))"
'

usage() {
  cat <<'EOF'
Usage: nix-cache-miss [options] [installable] [nix evaluation options...]

List the non-trivial derivations (anything with a compiler) that building
the installable would compile locally. The default installable is this
machine's NixOS system.

Options:
  --cache       Ask the binary caches, ignoring what this machine has already
                built (default). Use this before committing a change.
  --local       Only report what is missing from the local store too, i.e.
                what a build would compile right now.
  --host NAME   NixOS configuration to check (default: this machine).
  --flake REF   Flake holding the configuration (default: the dotfiles).
  --warn-only   Print the findings as a warning and exit 0.
  --porcelain   Print one line per compiled derivation to stdout, for
                scripts: <drv path> TAB <name> TAB <miss|allowed>.
  -h, --help    Show this help.

Exit status: 0 = nothing to compile, 1 = local compiles found,
2 = evaluation or query failed.
EOF
}

mode=cache
warn_only=0
porcelain=0
host="$default_host"
flake="$default_flake"
installable=""
nix_args=()

# Evaluation options are passed on to Nix; build-only options of
# `nix build` and `nixos-rebuild` (so callers can pass their arguments
# through unchanged) are skipped.
while (( $# > 0 )); do
  case "$1" in
    --cache) mode=cache ;;
    --local) mode=local ;;
    --warn-only) warn_only=1 ;;
    --porcelain) porcelain=1 ;;
    --host) host="${2:?--host needs a name}"; shift ;;
    --flake) flake="${2:?--flake needs a flake reference}"; shift ;;
    -h | --help) usage; exit 0 ;;
    --override-input | --override-flake | --option | --arg | --argstr)
      nix_args+=("$1" "${2:?}" "${3:?}"); shift 2 ;;
    -I | --include | --arg-from-file)
      nix_args+=("$1" "${2:?}"); shift ;;
    --impure | --show-trace | --refresh | --offline | --no-update-lock-file | \
      --no-write-lock-file | --recreate-lock-file)
      nix_args+=("$1") ;;
    -o | --out-link | --profile | -j | --max-jobs | --cores | --log-format | \
      --target-host | --build-host | --specialisation | -p | --profile-name)
      shift ;;
    -*) ;;
    *) [[ -n "$installable" ]] || installable="$1" ;;
  esac
  shift
done

if [[ -z "$installable" ]]; then
  installable="$flake#nixosConfigurations.$host.config.system.build.toplevel"
fi

fail() {
  printf 'nix-cache-miss: %s\n' "$*" >&2
  exit 2
}

if [[ "$installable" == /nix/store/*.drv ]]; then
  drv="$installable"
else
  drv="$(nix path-info --impure --derivation "${nix_args[@]}" "$installable")" ||
    fail "could not evaluate $installable"
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/nix-cache-miss.XXXXXX")"
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

if [[ "$mode" == cache ]]; then
  # An empty store sees only the binary caches: copy the derivation graph
  # into it and ask what it would have to build.
  store="$tmp/store"
  nix copy --quiet --no-check-sigs --to "$store" "$drv" ||
    fail "could not copy the derivations of $drv"
  dry=(nix build --dry-run --store "$store" "$drv^*")
else
  dry=(nix build --dry-run "$drv^*")
fi

"${dry[@]}" 2> "$tmp/dry-run" || {
  cat "$tmp/dry-run" >&2
  fail "dry run failed"
}

# Only the "will be built" block: indented store paths ending in .drv.
awk '/will be built:$/ { b = 1; next } /^[^ ]/ { b = 0 } b && /\.drv$/ { print $1 }' \
  "$tmp/dry-run" > "$tmp/built"

: > "$tmp/missing"
if [[ -s "$tmp/built" ]]; then
  xargs nix derivation show < "$tmp/built" > "$tmp/show.json" ||
    fail "could not read the derivations"
  jq -r "$classify" "$tmp/show.json" | sort -t $'\t' -k2 > "$tmp/missing"
fi

found=()
allowed=()
while IFS=$'\t' read -r path name why; do
  excepted=0
  for pattern in "${exceptions[@]}"; do
    if [[ "$name" =~ $pattern ]]; then
      excepted=1
      break
    fi
  done
  if (( excepted )); then
    allowed+=("  $name ($why)")
    (( porcelain )) && printf '%s\t%s\tallowed\n' "$path" "$name"
  else
    found+=("  $path"$'\n'"      $why")
    (( porcelain )) && printf '%s\t%s\tmiss\n' "$path" "$name"
  fi
done < "$tmp/missing"

if (( porcelain )); then
  (( ${#found[@]} == 0 || warn_only )) && exit 0
  exit 1
fi

total="$(wc -l < "$tmp/built")"
where="binary caches"
[[ "$mode" == local ]] && where="local store and binary caches"

if (( ${#allowed[@]} > 0 )); then
  printf 'nix-cache-miss: allowed local builds (see exceptions in the script):\n'
  printf '%s\n' "${allowed[@]}"
fi

if (( ${#found[@]} == 0 )); then
  printf 'nix-cache-miss: OK, nothing to compile (%s trivial derivations to build).\n' "$total"
  exit 0
fi

{
  printf 'nix-cache-miss: %s derivation(s) are not in the %s and would be compiled locally:\n' \
    "${#found[@]}" "$where"
  printf '%s\n' "${found[@]}"
  [[ "$installable" == *nixosConfigurations* ]] && cat <<'EOF'
Wait for the CI that publishes them to Cachix before switching:
  - Mesa, the kernel and Stilra: "Update packages" in HenrikDK2/nixos-x86-64-v3-repo
    (promotes main once pushed; then run `nix flake update` here),
  - everything else: "Cache packages" in HenrikDK2/nixos-dotfiles, after pushing this repository.
EOF
} >&2

(( warn_only )) && exit 0
exit 1
