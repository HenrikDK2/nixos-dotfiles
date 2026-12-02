# Body for pkgs.writeShellApplication: it adds the shebang and
# `set -euo pipefail`, so neither belongs here.

readonly GAME="FFXIPAL"
readonly DEFAULT_APP_ID=230350
readonly POL="SquareEnix/FINAL FANTASY XI"
readonly BACKUP_DIR="$HOME/FFXI_BACKUP"
readonly ARCHIVE="$HOME/FFXI_BACKUP.7z"

# XIris 1.0.6 (https://github.com/KraturLabs/XIris) is installed by copying
# these files beside pol.exe or the game loader. xiris.ini holds its settings.
readonly XIRIS_FILES=(
	d3d8.dll
	xiris-helper.exe
	nvngx_dlss.dll
	nvngx_dlssd.dll
	nvngx_dlssg.dll
	amd_fidelityfx_loader_dx12.dll
	amd_fidelityfx_upscaler_dx12.dll
	amd_fidelityfx_framegeneration_dx12.dll
	amd_fidelityfx_denoiser_dx12.dll
	xiris.ini
)
# Folders, relative to the game dir, where XIris may be installed. Windower
# (and its addons/xiris) is already backed up as a whole.
readonly XIRIS_DIRS=(
	"SquareEnix/PlayOnlineViewer"
	"$POL"
	.
)

die() { echo "$*" >&2; exit 1; }

library_dirs() {
	local root
	for root in ~/.steam/steam ~/.local/share/Steam ~/Games \
		~/.var/app/com.valvesoftware.Steam/.local/share/Steam \
		~/snap/steam/common/.local/share/Steam \
		/mnt/* /media/"${USER:-}"/* /run/media/"${USER:-}"/*; do
		[ -d "$root" ] || continue
		echo "$root"
		# `|| true`: a missing libraryfolders.vdf must not abort the loop
		grep -Poh '"path"\s+"\K[^"]+' "$root/steamapps/libraryfolders.vdf" 2>/dev/null || true
	done | xargs -rd '\n' -n1 readlink -f | awk '!seen[$0]++'
}

# Print the first <library>/steamapps/$1 (or <library>/$1) that exists
find_in_libraries() {
	local lib sa
	while read -r lib; do
		for sa in "$lib/steamapps" "$lib"; do
			if [ -d "$sa/$1" ]; then
				echo "$sa/$1"
				return 0
			fi
		done
	done < <(library_dirs)
	return 1
}

app_id() {
	local m
	m=$(grep -l "\"installdir\"[[:space:]]*\"$GAME\"" "$1"/appmanifest_*.acf 2>/dev/null | head -n1 || true)
	m=${m##*_}
	echo "${m%.acf}"
}

# Sets FFXI_DIR, APP_ID, PREFIX_DIR
locate() {
	[ -d "${FFXI_DIR:-}" ] \
		|| FFXI_DIR=$(find_in_libraries "common/$GAME") \
		|| FFXI_DIR=$(find ~ /mnt /media /run/media -maxdepth 7 -type d -path "*/common/$GAME" -print -quit 2>/dev/null)
	[ -d "$FFXI_DIR" ] || return 1

	local steamapps=${FFXI_DIR%/common/*}
	APP_ID=$(app_id "$steamapps")
	APP_ID=${APP_ID:-$DEFAULT_APP_ID}

	local pfx="compatdata/$APP_ID/pfx"
	if [ ! -d "${PREFIX_DIR:-}" ]; then
		if [ -d "$steamapps/$pfx" ]; then
			PREFIX_DIR="$steamapps/$pfx"
		else
			PREFIX_DIR=$(find_in_libraries "$pfx" || true)
		fi
	fi
	return 0
}

# Relative paths, under the game dir, of the files we care about
backup_items() {
	local dir file
	printf '%s\n' settings.xml Windower "$POL/USER" "$POL"/Tools*
	for dir in "${XIRIS_DIRS[@]}"; do
		for file in "${XIRIS_FILES[@]}"; do
			if [ "$dir" = . ]; then echo "$file"; else echo "$dir/$file"; fi
		done
	done
}

# Copy the files we care about from $1 to $2, keeping relative paths, and
# list each one copied. Missing items are skipped. Sets COPIED to the count.
transfer() {
	local item
	COPIED=0
	mkdir -p "$2"
	# The glob in backup_items expands relative to the cwd, so cd first
	pushd "$1" >/dev/null || return 1
	while IFS= read -r item; do
		# if, not `&&`: a missing optional item must not fail the function
		if [ -e "$item" ]; then
			cp -rf --parents -- "$item" "$2/" || { popd >/dev/null; return 1; }
			echo "  + $item"
			COPIED=$((COPIED + 1))
		fi
	done < <(backup_items)
	popd >/dev/null
}

# Say which XIris files were found, so a half-installed copy stands out
report_xiris() {
	local dir file found missing
	for dir in "${XIRIS_DIRS[@]}"; do
		[ -e "$1/$dir/d3d8.dll" ] || [ -e "$1/$dir/xiris-helper.exe" ] || continue
		missing=()
		found=0
		for file in "${XIRIS_FILES[@]}"; do
			[ "$file" = xiris.ini ] && continue # settings: optional
			if [ -e "$1/$dir/$file" ]; then found=$((found + 1)); else missing+=("$file"); fi
		done
		echo "XIris files in '$dir': $found of $((${#XIRIS_FILES[@]} - 1))"
		if [ "${#missing[@]}" -gt 0 ]; then
			echo "  Not found (fine if this isn't XIris, e.g. dgVoodoo): ${missing[*]}"
		fi
	done
}

write_installer() {
	{
		echo '#!/bin/bash'
		echo 'set -euo pipefail'
		declare -p GAME DEFAULT_APP_ID POL XIRIS_FILES XIRIS_DIRS
		declare -f die library_dirs find_in_libraries app_id locate backup_items transfer
		cat <<'EOS'
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
locate || die "FFXI isn't installed. Install it first, or set FFXI_DIR."
echo "Installing into: $FFXI_DIR"
transfer "$PWD" "$FFXI_DIR"
echo "FFXI backup installation complete ($COPIED items)."
EOS
	} > "$BACKUP_DIR/install.sh"
	chmod +x "$BACKUP_DIR/install.sh"
}

# Move an earlier archive aside instead of deleting it
keep_old_archive() {
	[ -e "$ARCHIVE" ] || return 0
	local old
	old="${ARCHIVE%.7z}-$(date -r "$ARCHIVE" +%Y%m%d-%H%M%S).7z"
	[ -e "$old" ] && die "Both $ARCHIVE and $old exist; move one away first."
	mv -- "$ARCHIVE" "$old"
	echo "Previous backup kept as: $old"
}

# 7z prompts for the password itself, keeping it out of `ps` and history
create_archive() {
	echo -e "\nEnter a backup password when prompted.\n"
	7z a -p -mhe=on "$ARCHIVE" "$BACKUP_DIR" || die "Archive failed; kept $BACKUP_DIR."
	rm -rf "$BACKUP_DIR"
	echo -e "\nBackup created: $ARCHIVE"
}

main() {
	locate || die "FFXI isn't installed. Set FFXI_DIR if it's in an unusual place."
	echo "Game:   $FFXI_DIR"
	echo "Prefix: ${PREFIX_DIR:-not found}"

	# A leftover staging dir is a failed earlier run's only copy: don't wipe it
	[ -e "$BACKUP_DIR" ] && die "$BACKUP_DIR already exists (left by an earlier run?). Move or delete it, then retry."

	echo -e "\nCopying:"
	transfer "$FFXI_DIR" "$BACKUP_DIR"
	if [ "$COPIED" -eq 0 ]; then
		rm -rf "$BACKUP_DIR"
		die "Nothing to back up in $FFXI_DIR."
	fi
	echo "$COPIED items copied."
	report_xiris "$FFXI_DIR"

	write_installer
	keep_old_archive
	create_archive
}

main
