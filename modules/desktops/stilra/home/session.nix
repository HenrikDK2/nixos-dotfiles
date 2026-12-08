{ host, lib, pkgs, ... }:

lib.mkIf host.isStilra {
  home.packages = [ pkgs.tux-manager ];

  programs.stilra.settings = {
    # display.scale from settings.nix, else 1.15.
    output.scale = lib.defaultTo 1.15 host.scale;
    keyboard-layouts = [ "dk" ];

    terminal = "alacritty";
    launcher = "stilra-seek";

    keybinds."Super+Return" = "terminal";
    keybinds."Mod+Space" = "launcher";
    # Stilra expects the evdev code for Delete (KEY_DELETE = 111).
    keybinds."Ctrl+Alt+code111" = "spawn ${lib.getExe pkgs.tux-manager}";
  };
}
