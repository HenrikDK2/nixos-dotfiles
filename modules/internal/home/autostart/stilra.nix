# dotfiles.autostart as Stilra app blocks (start, workspace, tile slot).
{ config, helpers, host, lib, pkgs, ... }:

let
  # silent: don't switch to the workspace.
  placement = app: {
    workspace = app.workspace;
    tile-slot = app.tileSlot;
    silent = true;
  };

  # Laptops: skip onlyOnAC apps on battery.
  command = app:
    lib.optionalString (host.isLaptop && app.onlyOnAC)
      "${pkgs.systemd}/bin/systemd-ac-power || exit 0; "
    + "exec ${helpers.autostartCommand host app}";

  # Without a tile slot, wait `delay` instead.
  startBlock = key: app: lib.nameValuePair "app ${key}" ({
    start._words = [ "${pkgs.bash}/bin/bash" "-c" (command app) ];
  } // (if app.tileSlot != null then placement app else {
    delay = "${toString app.delay}s";
  }));

  # Same placement for the app's other window ids.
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
