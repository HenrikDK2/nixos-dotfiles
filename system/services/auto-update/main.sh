readonly gate_flag=/run/gameboost/running.flag \
         gate_deferred=/run/nixos-upgrade.deferred \
         gate_stamp=/var/lib/generation-stamp \
         gate_min_age=86400 \
         flake="@flakeDir@"

# Never let root write into the user's working tree or Git metadata.
readonly as_flake_user=(runuser -u "@flakeUser@" --)
readonly git_cmd=("${as_flake_user[@]}" git -C "$flake"
  -c user.name="nixos-autoupgrade"
  -c user.email="autoupgrade@localhost")

# schedule_check EPOCH: one more check at that time (nixos-upgrade-due.timer).
# A wall-clock timer, so time spent asleep counts and a check that came due
# during sleep runs right after resume. The time is given in UTC: a local
# time is ambiguous in the hour repeated when daylight saving time ends.
schedule_check() {
  local when
  local -x TZ=UTC0
  printf -v when '%(%F %T UTC)T' "$1"
  systemctl stop nixos-upgrade-due.timer 2>/dev/null
  systemd-run --quiet --collect --unit=nixos-upgrade-due \
    --on-calendar="$when" \
    --timer-property=AccuracySec=1min \
    --timer-property=RemainAfterElapse=no \
    "$(command -v systemctl)" start --no-block nixos-upgrade.service ||
    echo "Could not schedule the next check; it runs at the next boot."
}

# After a successful upgrade (ExecStartPost): next check when it is due.
if [[ ${1:-} == schedule-next ]]; then
  schedule_check $((EPOCHSECONDS + gate_min_age))
  exit 0
fi

# Exit codes (ExecCondition): 0 = upgrade now, 1 = skip quietly,
# 255 = failed, so nixos-upgrade.service is retried (Restart=on-failure).

# ---------- Gate 1: GameBoost running ----------
# GameBoost's exit.sh starts the upgrade again when the game ends. In case
# it can't (GameBoost stopped mid-game), check again in an hour.
if [[ -e $gate_flag ]]; then
  : > "$gate_deferred"
  schedule_check $((EPOCHSECONDS + 3600))
  echo "GameBoost is running; skipping until the game ends."
  exit 1
fi
if [[ -e $gate_deferred || -L $gate_deferred ]]; then
  rm -f "$gate_deferred"
fi

# ---------- Gate 2: last upgrade too recent ----------
if read -r gate_created _ 2>/dev/null < "$gate_stamp"; then
  gate_age=$((EPOCHSECONDS - gate_created))
  if ((gate_age >= 0 && gate_age < gate_min_age)); then
    if ((gate_age < 3600)); then
      gate_ago="$((gate_age / 60)) min ago"
    else
      gate_ago="$((gate_age / 3600))h ago"
    fi
    gate_left=$((gate_min_age - gate_age))
    schedule_check $((gate_created + gate_min_age))
    echo "Last upgrade was $gate_ago (< $((gate_min_age / 3600))h); skipping," \
      "next check in $((gate_left / 3600))h $((gate_left % 3600 / 60))min."
    exit 1
  fi
fi

# ---------- Update flake (only reached when an upgrade is due) ----------
# Keep the lock as it was, to put it back if the update can't be used yet.
gate_lock_backup="$("${as_flake_user[@]}" mktemp)"
trap 'rm -f "$gate_lock_backup"' EXIT
"${as_flake_user[@]}" cp -- "$flake/flake.lock" "$gate_lock_backup"

if ! "${as_flake_user[@]}" nix flake update --flake "$flake"; then
  echo "flake update failed; retrying in an hour."
  exit 255
fi

# ---------- Skip if nothing changed since the last successful upgrade ----------
# An identical flake.lock would only rebuild the same system. The copy is
# saved by postStart (default.nix), only after a successful upgrade.
if cmp -s "$flake/flake.lock" /var/lib/nixos-upgrade.lock; then
  echo "Inputs unchanged since the last upgrade; skipping."
  schedule_check $((EPOCHSECONDS + gate_min_age))
  exit 1
fi

# ---------- Everything non-trivial must come from a binary cache ----------
# Nobody is there to decide whether compiling locally is worth it: wait
# until CI has published the missing packages (checked hourly).
if ! "${as_flake_user[@]}" nix-cache-miss --local --flake "$flake" --host "@hostName@"; then
  "${as_flake_user[@]}" cp -- "$gate_lock_backup" "$flake/flake.lock"
  schedule_check $((EPOCHSECONDS + 3600))
  echo "Some packages are not in a binary cache yet; retrying in an hour."
  exit 1
fi

# ---------- Commit updated flake.lock ----------
# Skip only if something OTHER than flake.lock is staged, so a leftover
# staged flake.lock (e.g. from an earlier failed commit) can't block us.
if ! "${git_cmd[@]}" diff --cached --quiet -- . ':(exclude)flake.lock'; then
  echo "Other changes are already staged; skipping flake.lock commit."
  exit 0
fi

if ! "${git_cmd[@]}" add -- flake.lock; then
  echo "Failed to stage flake.lock; skipping."
  exit 0
fi

if ! "${git_cmd[@]}" diff --cached --quiet -- flake.lock; then
  # Path-limited commit: only ever commits flake.lock.
  if ! "${git_cmd[@]}" commit -m "Update flake.lock" -- flake.lock; then
    echo "Failed to commit flake.lock; skipping."
    exit 0
  fi
else
  echo "flake.lock unchanged; nothing to commit."
fi
