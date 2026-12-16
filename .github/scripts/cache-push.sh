#!/usr/bin/env bash
# Publish what a switch to this configuration would otherwise compile.
#
# Runs nix-cache-miss on the `ci` host (same modules as the desktop, stand-in
# hardware) against the binary caches only, and for each derivation it
# reports:
#   - allowed  (nix-cache-miss exceptions: discord-unwrapped, lsfg-vk) -> skip;
#     these are never pushed.
#   - a `cache.packages` entry (system/core/cache.nix) whose licence allows
#     redistribution -> build, push the missing part of its runtime closure,
#     pin it as dotfiles-NAME with --keep-revisions 2.
#   - a `cache.internal` name (NixOS-internal glue such as setuid wrappers)
#     -> build and push.
#   - anything else -> not ours to push: Mesa, the kernel and Stilra come
#     from HenrikDK2/nixos-x86-64-v3-repo; anything new must be registered in
#     system/core/cache.nix first. Fails the run.
# Positive, fail-closed filter: nothing is pushed unless it is listed above
# and `redistributable` is true. Never push software whose licence forbids
# redistribution (discord, lsfg-vk).
# Finally nix-cache-miss must pass, else the run is red.
#
# Env: CACHE_NAME (default nixos-x86-64-v3-repo), CACHIX_AUTH_TOKEN, HOST
# (default ci). Extra arguments are passed to nix (e.g. --override-input).
set -euo pipefail

readonly host="${HOST:-ci}"
readonly cache_name="${CACHE_NAME:-nixos-x86-64-v3-repo}"
readonly cache_url="https://$cache_name.cachix.org"
readonly keep_revisions=2
nix_args=("$@")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

has_narinfo() {
  curl -sfI --retry 3 --max-time 30 "$1/$(basename "$2" | cut -c1-32).narinfo" >/dev/null
}

missing() {
  local path
  while IFS= read -r path; do
    [[ "$path" == *-debug ]] && continue
    has_narinfo "$cache_url" "$path" && continue
    has_narinfo https://cache.nixos.org "$path" && continue
    printf '%s\n' "$path"
  done
}

build() {
  nix build --no-link --print-out-paths --print-build-logs "$1^*" | grep -v -- '-debug$'
}

push() {
  local todo=()
  mapfile -t todo < <(nix path-info --recursive "$@" | missing)
  # The closure of a registered package must not drag in something that may
  # never be published.
  if printf '%s\n' "${todo[@]}" | grep -E '^/nix/store/[a-z0-9]{32}-(discord|lsfg-vk)'; then
    echo "::error::the closure above contains non-redistributable software; not pushing"
    return 1
  fi
  if (( ${#todo[@]} )); then
    echo "Pushing ${#todo[@]} path(s)"
    cachix push "$cache_name" "${todo[@]}"
  fi
}

pins=$(curl -sf --retry 3 --max-time 60 "https://app.cachix.org/api/v1/cache/$cache_name/pin" || echo '[]')
pin() {
  local name=$1 path=$2 current
  current=$(jq -r --arg name "$name" 'map(select(.name == $name))[0].lastRevision.storePath // ""' <<< "$pins")
  if [[ "$(basename "$current" | cut -c1-32)" == "$(basename "$path" | cut -c1-32)" ]]; then
    echo "Pinned already: $name"
  else
    cachix pin "$cache_name" "$name" "$path" --keep-revisions "$keep_revisions"
  fi
}

ncm=$(nix build --no-link --print-out-paths "${nix_args[@]}" \
  ".#nixosConfigurations.$host.config.system.build.nix-cache-miss")/bin/nix-cache-miss
nix eval --json "${nix_args[@]}" .#cachePackages > "$tmp/report.json"

status=0
"$ncm" --cache --porcelain --flake . --host "$host" "${nix_args[@]}" > "$tmp/misses" || status=$?
(( status <= 1 )) || { echo "::error::nix-cache-miss failed (exit $status)"; exit "$status"; }

failed=0
while IFS=$'\t' read -r drv name state; do
  if [[ "$state" == allowed ]]; then
    echo "Skipped (allowed local build, never pushed): $name"
    continue
  fi

  key=$(jq -r --arg drv "$drv" '.packages | to_entries[] | select(.value.drvPath == $drv) | .key' "$tmp/report.json")
  if [[ -n "$key" ]]; then
    if [[ "$(jq -r --arg k "$key" '.packages[$k].redistributable' "$tmp/report.json")" != true ]]; then
      echo "::error::$name ($key): licence does not allow redistribution; not pushing"
      failed=1
      continue
    fi
    echo "::group::$key ($name)"
    mapfile -t outputs < <(build "$drv")
    push "${outputs[@]}" || failed=1
    echo "::endgroup::"
    continue
  fi

  if jq -e --arg n "$name" '.internal | any(. as $re | $n | test($re))' "$tmp/report.json" >/dev/null; then
    echo "::group::internal: $name"
    mapfile -t outputs < <(build "$drv")
    push "${outputs[@]}" || failed=1
    echo "::endgroup::"
    continue
  fi

  echo "::error::$name is compiled by a switch but not published here. Mesa, the kernel and Stilra: wait for \"Update packages\" in HenrikDK2/nixos-x86-64-v3-repo, then 'nix flake update'. Anything else: register it in system/core/cache.nix (redistributable only) or avoid the local build."
  failed=1
done < "$tmp/misses"

# Protect what the current configuration uses; the previous revision stays.
# Pin names: dotfiles-KEY for the first output, dotfiles-KEY.N for others.
while IFS=$'\t' read -r name path; do
  if has_narinfo "$cache_url" "$path"; then
    pin "$name" "$path"
  fi
done < <(jq -r '.packages | to_entries[] | .key as $k | .value.outputs | to_entries[] |
  [("dotfiles-" + $k + (if .key == 0 then "" else ".\(.key)" end)), .value] | @tsv' "$tmp/report.json")

echo "Checking that nothing is left to compile"
"$ncm" --cache --flake . --host "$host" "${nix_args[@]}" || failed=1
exit "$failed"
