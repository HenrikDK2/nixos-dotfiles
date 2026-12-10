{ config, lib, pkgs, ... }:

let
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
      WALLPAPERS = "${../../../assets/wallpapers}";
      CACHE = "${config.xdg.cacheHome}/wallpapers";
      LINK = "${config.xdg.dataHome}/wallpapers/slideshow";
      SCALE = "";
      STATE = state;
    };
    text = builtins.readFile ./display-fit.sh;
  };
in
{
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
    Install.WantedBy = [ "plasma-workspace-wayland.target" ];
  };

  home.activation.display-fit-xwayland-scale =
    lib.hm.dag.entryAfter [ "configure-plasma" ] ''
      if [ -r ${lib.escapeShellArg state} ]; then
        run ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file kdeglobals \
          --group KScreen --key ScaleFactor "$(< ${lib.escapeShellArg state})"
      fi
    '';
}
