# Renders dotfiles.autostart (declared in modules/home/default.nix) as Stilra
# app blocks: Stilra starts each app itself, and places it on its workspace
# and tile slot when it has one.
{ config, helpers, host, lib, pkgs, ... }:

let
  # Opens on its workspace without switching to it.
  placement = app: {
    workspace = app.workspace;
    tile-slot = app.tileSlot;
    silent = true;
  };

  # Laptops: skip the onlyOnAC apps when logging in on battery.
  command = app:
    lib.optionalString (host.isLaptop && app.onlyOnAC)
      "${pkgs.systemd}/bin/systemd-ac-power || exit 0; "
    + "exec ${helpers.autostartCommand host app}";

  # "app <key>": starts the app and claims its tile slot, or waits `delay`
  # when it has none.
  startBlock = key: app: lib.nameValuePair "app ${key}" ({
    start._words = [ "${pkgs.bash}/bin/bash" "-c" (command app) ];
  } // (if app.tileSlot != null then placement app else {
    delay = "${toString app.delay}s";
  }));

  # "app <window id>": the same placement for the app's other window ids.
  windowBlocks = app: map (id: lib.nameValuePair "app ${id}" (placement app))
    (lib.optionals (app.tileSlot != null) app.windowIds);

  apps = config.dotfiles.autostart;
in
{
  config = lib.mkIf host.isStilra {
    programs.stilra.settings = lib.listToAttrs
      (lib.mapAttrsToList startBlock apps
        ++ lib.concatMap windowBlocks (lib.attrValues apps));
  };
}
