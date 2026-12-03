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

shopt -s nullglob

# Connected monitors: "<KWin output name> <width> <height>" per line. The
# first line of a connector's modes file is its native mode. KWin names the
# output after the connector without the cardN- prefix (card1-DP-1 is DP-1).
monitors() {
  local status dir mode name
  for status in /sys/class/drm/card*-*/status; do
    [ "$(< "$status")" = connected ] || continue
    dir=${status%/status}
    mode=$(head -n 1 "$dir/modes" 2> /dev/null) || continue
    [[ $mode =~ ^([0-9]+)x([0-9]+) ]] || continue
    name=${dir##*/}
    echo "${name#card*-} ${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
  done
}

# Use SCALE if set. Otherwise, scale up from 1.05 at 5120x1440
# by pixel count, with 1.0 for anything below that threshold.
scale_for() {
  awk -v w="$1" -v h="$2" -v fixed="${SCALE:-}" 'BEGIN {
    if (fixed != "") { printf "%g\n", fixed; exit }

    pixels = w * h
    threshold = 5120 * 1440
    if (pixels < threshold) { print "1.0"; exit }

    s = 1.05 + 0.15 * (pixels - threshold) / (2560 * 1440)
    printf "%g\n", int(s * 20 + 0.5) / 20
  }'
}

# kscreen-doctor talks to KWin over Wayland. The unit is ordered after KWin,
# but WAYLAND_DISPLAY may reach the user manager's environment a moment later.
wait_for_kwin() {
  local _
  for _ in $(seq 50); do
    if [ -z "${WAYLAND_DISPLAY:-}" ]; then
      WAYLAND_DISPLAY=$(systemctl --user show-environment |
        sed -n 's/^WAYLAND_DISPLAY=//p') || true
      [ -n "$WAYLAND_DISPLAY" ] && export WAYLAND_DISPLAY
    fi
    kscreen-doctor -j > /dev/null 2>&1 && return 0
    sleep 0.2
  done
  return 1
}

# KWin keeps a scale it was given (kwinoutputconfig.json), so it is only
# changed when it differs: a login with the same monitors changes nothing.
fit_scale() {
  local current name w h s now
  current=$(kscreen-doctor -j) || return 0
  while read -r name w h; do
    s=$(scale_for "$w" "$h")
    now=$(jq -r --arg n "$name" \
      '.outputs[] | select(.name == $n) | .scale' <<< "$current")
    [ -n "$now" ] || continue
    if awk -v a="$now" -v b="$s" 'BEGIN { exit !(a - b > 0.001 || b - a > 0.001) }'; then
      echo "$name: scale $now -> $s"
      kscreen-doctor "output.$name.scale.$s" || true
    fi
  done <<< "$1"
}

# Crops every wallpaper to WxH once per resolution (the first login at a new
# one does the work), then repoints LINK in one rename so plasmashell never
# sees it missing.
fit_wallpapers() {
  local size=$1 hash dir tmp img out
  hash=${WALLPAPERS##*/}
  hash=${hash:0:8}
  dir="$CACHE/$size-$hash"
  mkdir -p "$CACHE" "$(dirname "$LINK")"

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

  # Crops of earlier wallpaper sets are never used again.
  find "$CACHE" -mindepth 1 -maxdepth 1 ! -name "*-$hash" -exec rm -rf {} +

  link "$dir"
}

link() {
  ln -sfn "$1" "$LINK.new"
  mv -T "$LINK.new" "$LINK"
}

found=$(monitors)
if [ -z "$found" ]; then
  echo "No connected monitor could be read; using the original wallpapers."
  link "$WALLPAPERS"
  exit 0
fi

# The largest monitor by pixel count sets the wallpaper size and the scale
# XWayland apps get.
read -r _ w h < <(awk '{ print $2 * $3, $2, $3 }' <<< "$found" |
  sort -n | tail -n 1)

fit_wallpapers "${w}x${h}"

# For XWayland apps, which can't scale per monitor. plasma-manager clears
# kdeglobals at every switch (overrideConfig), so the value is also saved for
# display-fit.nix's activation step to write back after it.
xscale=$(scale_for "$w" "$h")
kwriteconfig6 --file kdeglobals --group KScreen --key ScaleFactor "$xscale"
mkdir -p "$(dirname "$STATE")"
echo "$xscale" > "$STATE"

if wait_for_kwin; then
  fit_scale "$found"
else
  echo "KWin did not answer; scale left as it is."
fi
