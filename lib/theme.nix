# Converts the terminal palette (modules/desktops/common/files/theme.nix) per terminal.
{ lib }:

let
  # "#ed1515" -> "237,21,21" (Konsole format).
  hexToRgb = hex:
    lib.concatMapStringsSep ","
      (i: toString (lib.fromHexString (builtins.substring i 2 hex)))
      [ 1 3 5 ];

  ansiOrder = [ "black" "red" "green" "yellow" "blue" "magenta" "cyan" "white" ];
in
{
  inherit hexToRgb;

  # For programs.konsole.customColorSchemes.<name>.
  konsoleColors = terminal:
    let
      entry = name: c: {
        ${name}.Color = hexToRgb c.normal;
        "${name}Faint".Color = hexToRgb c.faint;
        "${name}Intense".Color = hexToRgb c.intense;
      };
    in
    entry "Background" terminal.background
    // entry "Foreground" terminal.foreground
    // lib.mergeAttrsList
      (lib.imap0 (i: name: entry "Color${toString i}" terminal.colors.${name}) ansiOrder);

  # For programs.alacritty.settings.colors: faint = dim, intense = bright.
  alacrittyColors = terminal: {
    primary = {
      background = terminal.background.normal;
      foreground = terminal.foreground.normal;
      dim_foreground = terminal.foreground.faint;
      bright_foreground = terminal.foreground.intense;
    };
    normal = lib.mapAttrs (_: c: c.normal) terminal.colors;
    bright = lib.mapAttrs (_: c: c.intense) terminal.colors;
    dim = lib.mapAttrs (_: c: c.faint) terminal.colors;
  };
}
