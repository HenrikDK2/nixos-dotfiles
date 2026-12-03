{ config, lib, osConfig, pkgs, ... }:

let
  scale = osConfig.dotfiles.display.scale;
  state = "${config.xdg.stateHome}/display-fit/xwayland-scale";

  display-fit = pkgs.writeShellApplication {
    name = "display-fit";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gawk
      gnused
      imagemagick
      jq
      systemd
      kdePackages.kconfig
      kdePackages.libkscreen
    ];
    runtimeEnv = {
      WALLPAPERS = "${./files/Wallpapers}";
      CACHE = "${config.xdg.cacheHome}/wallpapers";
      LINK = "${config.xdg.dataHome}/wallpapers/slideshow";
      SCALE = if scale == null then "" else lib.strings.floatToString scale;
      STATE = state;
    };
    text = builtins.readFile ./display-fit.sh;
  };
in
lib.mkIf (osConfig.dotfiles.desktop == "plasma") {
  # Monitor resolution is only known at login, so the wallpaper crop and the
  # scale happen then: after KWin is up (kscreen-doctor needs it) and before
  # plasmashell loads the wallpaper.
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
    # The Wayland session target; it pulls in KWin and plasmashell.
    Install.WantedBy = [ "plasma-workspace-wayland.target" ];
  };

  # plasma-manager empties kdeglobals at every switch, which would leave
  # XWayland apps unscaled until the next login: write back the fixed scale
  # from settings.nix, else the one the last login worked out.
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
