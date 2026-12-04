{ config, pkgs, lib, ... }:

let
  # The seeded config names paths in the user's home (save path, log folder,
  # theme file); the repo copy has @HOME@ in their place.
  configSeed = pkgs.runCommand "qBittorrent" { } ''
    cp -r ${./files/.config/qBittorrent} $out
    chmod -R u+w $out
    substituteInPlace $out/qBittorrent.conf \
      --subst-var-by HOME ${lib.escapeShellArg config.home.homeDirectory}
  '';
in
{
  config = lib.mkIf (lib.elem "downloads" config.dotfiles.bundles) {
    home.packages = [
      pkgs.qbittorrent
    ];

    home.activation.qbittorrentFiles =
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        # Copy a directory's contents into a destination without overwriting
        # existing files, and without inheriting read-only store permissions.
        seedDir() {
          src="$1"
          dst="$2"

          [ -d "$dst" ] || $DRY_RUN_CMD ${pkgs.coreutils}/bin/mkdir -p "$dst"
          # `|| true`: cp -n may return non-zero when it skips existing files.
          $DRY_RUN_CMD ${pkgs.coreutils}/bin/cp -rn \
            --no-preserve=mode,ownership \
            -- "$src/." "$dst/" || true

          # Fix permissions only on what was seeded. A chmod -R of all of $dst
          # would walk qBittorrent's own data (torrent resume files, logs, RSS)
          # on every activation and bump each file's ctime, which makes
          # ctime-based backup tools re-read them.
          # Symlinks are skipped, as chmod -R skips them while recursing.
          # One chmod covers all of them.
          targets=()
          for entry in "$src"/* "$src"/.[!.]* "$src"/..?*; do
            target="$dst/''${entry##*/}"
            [ -e "$entry" ] && [ -e "$target" ] && [ ! -L "$target" ] || continue
            targets+=("$target")
          done
          if [ ''${#targets[@]} -gt 0 ]; then
            $DRY_RUN_CMD ${pkgs.coreutils}/bin/chmod -R u+rwX -- "''${targets[@]}"
          fi
        }

        seedDir "${configSeed}"      "$HOME/.config/qBittorrent"
        seedDir "${./files/.local/share/qBittorrent}" "$HOME/.local/share/qBittorrent"

        # The seed above never overwrites, so merge these keys into the existing
        # config (also in the seed for fresh installs): slower UI refresh, no
        # LAN peer discovery multicast, no speed-graph sampling, and a 64 MiB
        # disk write queue instead of the 100 MiB default that came with
        # libtorrent 2.1 (about 30 MiB lower peak memory while downloading;
        # 64 rather than 32 so big pieces still write at full speed). Only while
        # qBittorrent is closed, as it writes its config back on exit.
        conf="$HOME/.config/qBittorrent/qBittorrent.conf"
        # The running process is the wrapper's .qbittorrent-wrapped (comm
        # ".qbittorrent-wr"), so match the command line.
        # One crudini run for all four keys (each run is a Python start): it
        # applies them in order and writes the file once, only if it changed.
        if [ -f "$conf" ] && ! ${pkgs.procps}/bin/pgrep -u "$(id -u)" -f '(^|/)\.?qbittorrent(-wrapped)?( |$)' >/dev/null; then
          $DRY_RUN_CMD ${pkgs.crudini}/bin/crudini \
            --set "$conf" BitTorrent 'Session\RefreshInterval' 3000 \
            --set "$conf" BitTorrent 'Session\LSDEnabled' false \
            --set "$conf" BitTorrent 'Session\DiskQueueSize' 67108864 \
            --set "$conf" SpeedWidget Enabled false
        fi
      '';
  };
}
