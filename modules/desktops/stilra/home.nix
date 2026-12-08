{ flakePkgs, helpers, inputs, host, theme, lib, pkgs, ... }:

{
  imports = [ inputs.stilra.homeManagerModules.stilra ];

  config = lib.mkIf host.isStilra {
    home.packages = [
      pkgs.tux-manager
      pkgs.monaspace.static
      flakePkgs.monaspace-argon-nf
    ];

    # Record Stilra performance traces from login (dumped with stilra-profile).
    home.sessionVariables.STILRA_PROFILE = "1";

    # Match the Plasma Konsole "Clean" profile: Monaspace 14, 70 % opaque, blurred behind.
    programs.alacritty = {
      enable = true;
      settings = {
        font = {
          normal.family = "Monaspace Argon NF";
          size = theme.terminal.fontSize;
        };
        window = {
          inherit (theme.terminal) opacity blur;
          padding = {
            x = 8;
            y = 8;
          };
        };
        # The same palette as Konsole on Plasma.
        colors = helpers.theme.alacrittyColors theme.terminal;
      };
    };

    programs.stilra = {
      enable = true;
      # All Stilra components are enabled by default by the upstream modules.
      # The autostart apps are added by modules/internal/home/autostart/stilra.nix.
      settings = {
        output.scale =
          if host.scale == null then 1.15 else host.scale;
        terminal = "alacritty";
        launcher = "stilra-seek";
        keyboard-layouts = [ "dk" ];
        keybinds."Super+Return" = "terminal";
        keybinds."Mod+Space" = "launcher";
        # Stilra expects the evdev code for Delete (KEY_DELETE = 111).
        keybinds."Ctrl+Alt+code111" = "spawn ${lib.getExe pkgs.tux-manager}";
        panel = {
          enabled = true;
          dock = [ "Alacritty" "firefox" "files" ];
        };
        # Use the shared Plasma and Stilra wallpaper collection.
        # Stilra crops each image to the monitor.
        wallpaper = {
          path = "${theme.wallpapers}";
          mode = "fill";
          color = "#1e1e2e";
          interval = "20m";
          order = "random";
          transition = "fade";
        };
      };
    };
  };
}
