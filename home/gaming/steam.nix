{ lib, pkgs, ... }:

let
  defaultCompatTool = "proton-cachyos-x86_64-v3";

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
  home.packages = [ pkgs.steam ];

  xdg.dataFile."Steam/compatibilitytools.d/proton-cachyos-x86_64-v3".source =
    "${pkgs.proton-cachyos-x86_64-v3}/share/steam/compatibilitytools.d/proton-cachyos-x86_64-v3";

  systemd.user.services.steam-set-default-proton = {
    Unit = {
      Description = "Set Steam's default compatibility tool";
      Before = [ "app-steam@autostart.service" "xdg-desktop-autostart.target" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = lib.getExe setDefaultProton;
    };
    Install.WantedBy = [ "default.target" ];
  };
}

