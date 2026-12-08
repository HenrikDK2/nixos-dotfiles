{ config, host, theme, lib, pkgs, ... }:

let
  scale = host.scale;
  state = "${config.xdg.stateHome}/display-fit/xwayland-scale";

  display-fit = pkgs.writeShellApplication {
    name = "display-fit";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      imagemagick
      jq
      systemd
      kdePackages.kconfig
      kdePackages.libkscreen
    ];
    runtimeEnv = {
      WALLPAPERS = "${theme.wallpapers}";
      CACHE = "${config.xdg.cacheHome}/wallpapers";
      LINK = "${config.xdg.dataHome}/wallpapers/slideshow";
      SCALE = if scale == null then "" else lib.strings.floatToString scale;
      STATE = state;
    };
    text = builtins.readFile ./display-fit.sh;
  };
in
lib.mkIf host.isPlasma {
  # Monitors are only known at login: run after KWin (kscreen-doctor needs it)
  # and before plasmashell loads the wallpaper.
  systemd.user.services.display-fit = {
    Unit = {
      Description = "Fit scale and wallpapers to the connected monitors";
      After = [ "plasma-kwin_wayland.service" ];
      Before = [ "plasma-plasmashell.service" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = lib.getExe display-fit;
      Slice = "session.slice";
    };
    # Pulls in KWin and plasmashell.
    Install.WantedBy = [ "plasma-workspace-wayland.target" ];
  };

  # plasma-manager empties kdeglobals each switch; restore the XWayland scale
  # (settings.nix's, else the last login's).
  home.activation.display-fit-xwayland-scale =
    let
      kwrite = v: ''
        run ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file kdeglobals \
          --group KScreen --key ScaleFactor "${v}"
      '';
    in
    lib.hm.dag.entryAfter [ "configure-plasma" ] (
      if scale != null then kwrite (lib.strings.floatToString scale) else ''
        if [ -r ${lib.escapeShellArg state} ]; then
          ${kwrite "$(< ${lib.escapeShellArg state})"}
        fi
      ''
    );
}
