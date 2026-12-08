{ config, flakePkgs, host, user, lib, pkgs, ... }:

let
  # Default compatibility tool for all Steam titles (Steam > Settings >
  # Compatibility). Steam's own list can still override it per game.
  defaultCompatTool = "proton-cachyos-x86_64-v3";

  # Writes the default into Steam's config.vdf at login, before Steam's
  # autostart, and only when it changed since the last successful run: a
  # stamp holds the tool name. After that, a different default picked in
  # Steam's settings stays until the value here changes. Skipped while Steam
  # runs (Steam rewrites config.vdf on exit) and before Steam's first start
  # (no config.vdf yet); both retry at the next login.
  setDefaultProton = pkgs.writeShellApplication {
    name = "steam-set-default-proton";
    runtimeInputs = with pkgs; [ coreutils diffutils gawk procps ];
    text = ''
      vdf="''${XDG_DATA_HOME:-$HOME/.local/share}/Steam/config/config.vdf"
      stamp="''${XDG_STATE_HOME:-$HOME/.local/state}/steam-set-default-proton.stamp"
      tool=${lib.escapeShellArg defaultCompatTool}

      # Runs at every login and nearly always stops here, so the stamp is
      # read by the shell itself, not by cat (bash 5.3 doesn't even fork for
      # $(< file)). A missing or unreadable stamp reads as empty. The -r
      # test comes first because under bash 5.2 with errexit (which
      # writeShellApplication sets) a $(< file) that cannot open its file
      # ends the script even after ||; bash 5.3 does not, but the check
      # keeps the first run (no stamp yet) working on either.
      stored=
      [ -r "$stamp" ] && { stored=$(< "$stamp"); } 2>/dev/null || true
      [ "$stored" != "$tool" ] || exit 0
      [ -f "$vdf" ] || exit 0
      if pgrep -u "$EUID" -x steam >/dev/null; then
        exit 0
      fi

      tmp=$(mktemp "$vdf.XXXXXX")
      trap 'unlink "$tmp" 2>/dev/null || true' EXIT
      if ! awk -v tool="$tool" -f ${./set-default-proton.awk} "$vdf" > "$tmp"; then
        echo "config.vdf has an unexpected layout; left unchanged" >&2
        exit 1
      fi
      if ! cmp -s "$tmp" "$vdf"; then
        chmod --reference="$vdf" "$tmp"
        mv "$tmp" "$vdf"
      fi
      mkdir -p "''${stamp%/*}"
      printf '%s\n' "$tool" > "$stamp"
    '';
  };
in
{
  config = lib.mkIf (user.has "gaming") {
    home.packages = [ pkgs.steam ];

    dotfiles.autostart.steam = {
      name = "Steam";
      exec = "${pkgs.steam}/bin/steam";
      minimizedFlag = "-silent";
      # Steam prints constantly and keeps its own logs in
      # ~/.local/share/Steam/logs, so the journal copy is just writes.
      discardOutput = true;
      # Stilra starts Steam on battery too; other desktops skip it then.
      onlyOnAC = !host.isStilra;
      workspace = 2;
      tileSlot = 3;
      # Its main window's X11 class.
      windowIds = [ "Steam" ];
    };

    # Expose CachyOS Proton to Steam.
    xdg.dataFile."Steam/compatibilitytools.d/proton-cachyos-x86_64-v3".source =
      "${flakePkgs.proton-cachyos-x86_64-v3}/share/steam/compatibilitytools.d/proton-cachyos-x86_64-v3";

    systemd.user.services.steam-set-default-proton = {
      Unit = {
        Description = "Set Steam's default compatibility tool";
        # Steam is started by its XDG autostart entry (absent on laptops on
        # battery, where Before= on it is a no-op).
        Before = [ "app-steam@autostart.service" "xdg-desktop-autostart.target" ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe setDefaultProton;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}

### Below is a clean way to redirect to another .exe in steam launch options
# cmd=(%command%); cmd[-1]="/path/to/your/custom.exe"; "${cmd[@]}"

# Possible to add envs like this:
# cmd=(%command%); cmd[-1]="/path/to/your/custom.exe"; env PROTON_LOG=1 "${cmd[@]}"
