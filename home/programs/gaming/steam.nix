{ config, lib, pkgs, ... }:

{
  home.packages = [ pkgs.steam ];

  # Expose CachyOS Proton to Steam.
  xdg.dataFile."Steam/compatibilitytools.d/proton-cachyos-x86_64-v3".source =
    "${pkgs.proton-cachyos-x86_64-v3}/share/steam/compatibilitytools.d/proton-cachyos-x86_64-v3";

  programs.steam.config = {
    enable = true;
    defaultCompatTool = "proton-cachyos-x86_64-v3";
    # A config change made while Steam is open is applied at the next login
    # (before Steam starts) instead of keeping a Python process waiting for
    # Steam to exit.
    onSteamRunning = "skip";
  };

  # Run the patcher (Python) at login only when its config changed: stamp a
  # hash of it after a run that really patched. oneshot so ExecStartPost waits
  # for a successful exit (upstream's Type=exec would stamp at once). The
  # patcher also exits 0 without patching while Steam runs or before Steam is
  # installed, so those two cases don't stamp. Delete the stamp to force a run.
  systemd.user.services.steam-config-patcher.Service = let
    id = builtins.hashString "sha256" (builtins.toJSON config.programs.steam.config);
    stamp = "%S/steam-config-patcher.stamp";
  in {
    Type = lib.mkForce "oneshot";
    ExecCondition = "${pkgs.runtimeShell} -c '[ \"$(cat ${stamp} 2>/dev/null)\" != ${id} ]'";
    ExecStartPost = "${pkgs.runtimeShell} -c 'if [ -d %h/.local/share/Steam/config ] && ! ${pkgs.procps}/bin/pgrep -u %U -x steam >/dev/null; then echo ${id} > ${stamp}; fi'";
  };
}

### Below is a clean way to redirect to another .exe in steam launch options
# cmd=(%command%); cmd[-1]="/path/to/your/custom.exe"; "${cmd[@]}"

# Possible to add envs like this:
# cmd=(%command%); cmd[-1]="/path/to/your/custom.exe"; env PROTON_LOG=1 "${cmd[@]}"
