{ config, inputs, lib, osConfig, pkgs, ... }:

let
  isLaptop = osConfig.dotfiles.hardware.formFactor == "laptop";
  # Stilra launches configured apps itself. The common XDG entries also
  # serve the Plasma fallback session.
  autostart = lib.mapAttrs' (name: app: lib.nameValuePair "app ${name}" {
    delay = "${toString app.delay}s";
    start._words = [ "${pkgs.bash}/bin/bash" "-c" (
      lib.optionalString (isLaptop && app.onlyOnAC)
        "${pkgs.systemd}/bin/systemd-ac-power || exit 0; "
      + "exec ${app.exec}"
    ) ];
  }) config.dotfiles.autostart;
in

{
  imports = [ inputs.stilra.homeManagerModules.stilra ];

  config = lib.mkIf (osConfig.dotfiles.desktop == "stilra") {
    home.packages = [
      pkgs.lookapp-lto-x86_64-v3
      pkgs.monaspace.static
      # Same Nerd Font fallback as the Konsole module, without the 670 MB superfamily.
      (pkgs.runCommandLocal "monaspace-argon-nf" { } ''
        install -Dm444 -t $out/share/fonts/opentype \
          ${pkgs.monaspace.nerdfonts}/share/fonts/opentype/MonaspaceArgonNF-{Regular,Bold,Italic,BoldItalic}.otf
      '')
    ];

    # Record Stilra performance traces from login (dumped with stilra-profile).
    home.sessionVariables.STILRA_PROFILE = "1";

    # Match the Plasma Konsole "Clean" profile: Monaspace 14, 70 % opaque, blurred behind.
    programs.alacritty = {
      enable = true;
      settings = {
        font = {
          normal.family = "Monaspace Argon NF";
          size = 14;
        };
        window = {
          opacity = 0.7;
          blur = true;
        };
        # The Konsole "Clean" scheme (plasma/home/konsole.nix): Faint maps to dim, Intense to bright.
        colors = {
          primary = {
            background = "#232627";
            foreground = "#fcfcfc";
            dim_foreground = "#eff0f1";
            bright_foreground = "#3daee9";
          };
          normal = {
            black = "#232627";
            red = "#ed1515";
            green = "#11d116";
            yellow = "#f67400";
            blue = "#1d99f3";
            magenta = "#9b59b6";
            cyan = "#1abc9c";
            white = "#fcfcfc";
          };
          bright = {
            black = "#7f8c8d";
            red = "#c0392b";
            green = "#1cdc9a";
            yellow = "#fdbc4b";
            blue = "#3daee9";
            magenta = "#8e44ad";
            cyan = "#16a085";
            white = "#ffffff";
          };
          dim = {
            black = "#31363b";
            red = "#783228";
            green = "#17a262";
            yellow = "#b65619";
            blue = "#1b668f";
            magenta = "#614a73";
            cyan = "#186c60";
            white = "#63686d";
          };
        };
      };
    };

    programs.stilra = {
      enable = true;
      # All Stilra components are enabled by default by the upstream modules.
      settings = autostart // {
        output.scale =
          if osConfig.dotfiles.display.scale == null then 1.15 else osConfig.dotfiles.display.scale;
        terminal = "alacritty";
        keyboard-layouts = [ "dk" ];
        keybinds."Super+Return" = "terminal";
        # Look registers hotkeys only on GNOME, KDE, Sway and Hyprland; a second launch toggles it.
        keybinds."Alt+Space" = "spawn lookapp";
        panel = {
          enabled = true;
          dock = [ "Alacritty" "firefox" "files" ];
        };
        # Same slideshow as Plasma (plasma/home/workspace.nix): the wallpapers folder,
        # changing every 20 minutes. Stilra crops each image to the monitor itself.
        wallpaper = {
          path = "${../plasma/home/files/Wallpapers}";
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
