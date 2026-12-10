# Fits Plasma to the connected monitors at login: the scale of each monitor
# and wallpapers cropped to the largest one. Nix can't read display info at
# build time, so this runs between KWin's start and plasmashell's.
#
# Set by display-fit.nix:
#   WALLPAPERS  the original images (a store path)
#   CACHE       where crops are kept, one folder per resolution and source
#   LINK        the stable path the slideshow points at
#   SCALE       a fixed scale for every monitor, or empty for automatic
#   STATE       where the XWayland scale is saved for Home Manager switches
#
# It runs on the login path, so it sticks to shell builtins where they do the
# same job: each external tool is a fork and exec before plasmashell starts.

shopt -s nullglob

# Connected monitors, in the arrays names (KWin output name), widths and
# heights. The first line of a connector's modes file is its native mode.
# KWin names the output after the connector without the cardN- prefix
# (card1-DP-1 is DP-1). Filled in this shell rather than printed for a
# $(...), and read with builtins (bash 5.3 reads $(< file) without forking),
# so the scan runs no program.
names=() widths=() heights=()
monitors() {
  local status dir mode name
  for status in /sys/class/drm/card*-*/status; do
    [ "$(< "$status")" = connected ] || continue
    dir=${status%/status}
    # The first line, or a last line without a newline; an unreadable file
    # is skipped, an empty one fails the match below.
    mode=
    { IFS= read -r mode || [ -n "$mode" ]; } 2> /dev/null < "$dir/modes" || continue
    [[ $mode =~ ^([0-9]+)x([0-9]+) ]] || continue
    name=${dir##*/}
    names+=("${name#card*-}")
    widths+=("${BASH_REMATCH[1]}")
    heights+=("${BASH_REMATCH[2]}")
  done
}

# Prints one scale per "<width> <height>" line on stdin, so a single awk
# serves every monitor. Use SCALE if set. Otherwise, scale up from 1.05 at
# 5120x1440 by pixel count, with 1.0 for anything below that threshold.
scales_for() {
  awk -v fixed="${SCALE:-}" '{
    if (fixed != "") { printf "%g\n", fixed; next }

    pixels = $1 * $2
    threshold = 5120 * 1440
    if (pixels < threshold) { print "1.0"; next }

    s = 1.05 + 0.15 * (pixels - threshold) / (2560 * 1440)
    printf "%g\n", int(s * 20 + 0.5) / 20
  }'
}

# kscreen-doctor talks to KWin over Wayland. The unit is ordered after KWin,
# but WAYLAND_DISPLAY may reach the user manager's environment a moment later.
# The shell picks WAYLAND_DISPLAY out of show-environment itself (no sed).
# The answer that shows KWin is up is kept in kscreen_json for fit_scale, so
# kscreen-doctor (a Qt program) starts once less.
kscreen_json=
wait_for_kwin() {
  local i env re=$'(^|\n)WAYLAND_DISPLAY=([^\n]*)'
  for ((i = 0; i < 50; i++)); do
    if [ -z "${WAYLAND_DISPLAY:-}" ]; then
      env=$(systemctl --user show-environment) || true
      WAYLAND_DISPLAY=
      [[ $env =~ $re ]] && WAYLAND_DISPLAY=${BASH_REMATCH[2]}
      [ -n "$WAYLAND_DISPLAY" ] && export WAYLAND_DISPLAY
    fi
    kscreen_json=$(kscreen-doctor -j 2> /dev/null) && return 0
    sleep 0.2
  done
  return 1
}

# KWin keeps a scale it was given (kwinoutputconfig.json), so it is only
# changed when it differs: a login with the same monitors changes nothing.
# Every monitor is decided from the JSON wait_for_kwin kept, read before any
# change. The lookup and the comparison stay one jq and one awk per monitor:
# a single run for all of them would have to pass the values through a
# tab/newline-separated table, which a scale printed over several lines (a
# non-number) or an output name with a tab would garble.
fit_scale() {
  local i now
  for i in "${!names[@]}"; do
    now=$(jq -r --arg n "${names[i]}" \
      '.outputs[] | select(.name == $n) | .scale' <<< "$kscreen_json")
    [ -n "$now" ] || continue
    if awk -v a="$now" -v b="${scales[i]}" 'BEGIN { exit !(a - b > 0.001 || b - a > 0.001) }'; then
      echo "${names[i]}: scale $now -> ${scales[i]}"
      kscreen-doctor "output.${names[i]}.scale.${scales[i]}" || true
    fi
  done
}

# Crops every wallpaper to WxH once per resolution (the first login at a new
# one does the work), then repoints LINK in one rename so plasmashell never
# sees it missing.
fit_wallpapers() {
  local size=$1 hash dir tmp img out entry stale=()
  hash=${WALLPAPERS##*/}
  hash=${hash:0:8}
  dir="$CACHE/$size-$hash"
  # mkdir -p only when a folder is missing: after the first login both exist.
  [[ -d $CACHE && -d ${LINK%/*} ]] || mkdir -p "$CACHE" "${LINK%/*}"

  if [ ! -d "$dir" ]; then
    tmp=$(mktemp -d "$CACHE/.tmp.XXXXXX")
    chmod 755 "$tmp"
    for img in "$WALLPAPERS"/*; do
      out="$tmp/${img##*/}"
      case "$img" in
        *.png)
          if [ "$(magick identify -format '%wx%h' "${img}[0]")" = "$size" ]; then
            ln -s "$img" "$out"
          else
            magick "$img" -resize "$size^" -gravity center -extent "$size" "$out"
          fi
          ;;
        *)
          magick "$img" -resize "$size^" -gravity center -extent "$size" -quality 92 "$out"
          ;;
      esac
    done
    mv -T "$tmp" "$dir"
  fi

  # Crops of earlier wallpaper sets are never used again, and neither is a
  # .tmp.* folder an interrupted run left (dotglob: hidden entries count too).
  # rm only runs when there is something to delete. A symlinked CACHE is
  # left alone, as the find this replaces never descended into a symlink
  # given as its starting point.
  if [ ! -L "$CACHE" ]; then
    shopt -s dotglob
    for entry in "$CACHE"/*; do
      [[ ${entry##*/} == *-"$hash" ]] || stale+=("$entry")
    done
    shopt -u dotglob
  fi
  [ "${#stale[@]}" -eq 0 ] || rm -rf -- "${stale[@]}"

  link "$dir"
}

link() {
  ln -sfn "$1" "$LINK.new"
  mv -T "$LINK.new" "$LINK"
}

monitors
if [ "${#names[@]}" -eq 0 ]; then
  echo "No connected monitor could be read; using the original wallpapers."
  link "$WALLPAPERS"
  exit 0
fi

# Every monitor's scale, in the order of names.
sizes=
for i in "${!names[@]}"; do
  sizes+="${widths[i]} ${heights[i]}"$'\n'
done
scale_out=$(scales_for <<< "${sizes%$'\n'}")
mapfile -t scales <<< "$scale_out"

# The largest monitor by pixel count sets the wallpaper size and the scale
# XWayland apps get. A tie goes to the line `sort -n | tail -n 1` would pick
# from "<pixels> <width> <height>": the one that collates last.
best=
for i in "${!names[@]}"; do
  pixels=$((10#${widths[i]} * 10#${heights[i]}))
  line="$pixels ${widths[i]} ${heights[i]}"
  if [ -z "$best" ] || ((pixels > best_pixels)) ||
    { ((pixels == best_pixels)) && [[ $line > $best_line ]]; }; then
    best=$i best_pixels=$pixels best_line=$line
  fi
done
w=${widths[best]} h=${heights[best]}

fit_wallpapers "${w}x${h}"

# For XWayland apps, which can't scale per monitor. plasma-manager clears
# kdeglobals at every switch (overrideConfig), so the value is also saved for
# display-fit.nix's activation step to write back after it.
xscale=${scales[best]}
kwriteconfig6 --file kdeglobals --group KScreen --key ScaleFactor "$xscale"
[ -d "${STATE%/*}" ] || mkdir -p "${STATE%/*}"
echo "$xscale" > "$STATE"

if wait_for_kwin; then
  fit_scale
else
  echo "KWin did not answer; scale left as it is."
fi
