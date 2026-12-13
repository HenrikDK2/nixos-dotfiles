{ config, inputs, lib, pkgs, ... }:

let
  tile = slot: {
    workspace = 2;
    tile-slot = slot;
    silent = true;
  };

  app = slot: command: tile slot // {
    start._words = [ "${pkgs.bash}/bin/bash" "-c" "exec ${command}" ];
  };
in
{
  imports = [ inputs.stilra.homeManagerModules.stilra ];

  home.pointerCursor = {
    name = "Sunity-cursors";
    package = inputs.stilra.packages.${pkgs.stdenv.hostPlatform.system}.sunity-cursors;
  };

  programs.thunderbird.policies.ExtensionSettings."farahats9@yahoo.com".installation_mode = "blocked";

  home.packages = [
    pkgs.monaspace.static
    (pkgs.runCommandLocal "monaspace-argon-nf" { } ''
      install -Dm444 -t $out/share/fonts/opentype \
        ${pkgs.monaspace.nerdfonts}/share/fonts/opentype/MonaspaceArgonNF-{Regular,Bold,Italic,BoldItalic}.otf
    '')
  ];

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
        padding = {
          x = 8;
          y = 8;
        };
      };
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

    globalShortcuts.discord.discord-push-to-mute = {
      key = "Mouse5";
      ignoreAdditionalModifiers = true;
    };

    settings = {
      "app thunderbird" = app 1 "${config.programs.thunderbird.finalPackage}/bin/thunderbird";
      "app discord" = app 2 "${pkgs.discord}/bin/discord" // {
        # Keep native pointer events even when an older compositor reloads this profile.
        side-button-keys = false;
      };
      "app steam" = app 3 "${pkgs.steam}/bin/steam >/dev/null 2>&1";
      "app Steam" = tile 3;

      gaps = { inner = 0; outer = 0; };
      output.scale = 1.15;
      terminal = "alacritty";
      launcher = "stilra-seek";
      keyboard-layouts = [ "dk" ];

      keybinds."Super+Return" = "terminal";
      keybinds."Mod+Space" = "launcher";

      panel = {
        enabled = true;
        dock = [ "Alacritty" "firefox" "files" ];
      };

      wallpaper = {
        path = "${../../assets/wallpapers}";
        mode = "fill";
        color = "#1e1e2e";
        interval = "20m";
        order = "random";
        transition = "fade";
      };
    };
  };
}
