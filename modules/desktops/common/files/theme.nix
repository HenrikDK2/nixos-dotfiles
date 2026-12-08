# The shared look of the desktops: the terminal palette (Konsole on Plasma,
# Alacritty on Stilra) and the wallpaper collection. Modules read it as the
# `theme` argument.
{
  # The Konsole "Clean" scheme, a Breeze-compatible dark palette. Each colour
  # has a normal, a faint (dim) and an intense (bright) variant.
  terminal = {
    background = { normal = "#232627"; faint = "#31363b"; intense = "#000000"; };
    foreground = { normal = "#fcfcfc"; faint = "#eff0f1"; intense = "#3daee9"; };

    # The 8 ANSI colours, in order.
    colors = {
      black   = { normal = "#232627"; faint = "#31363b"; intense = "#7f8c8d"; };
      red     = { normal = "#ed1515"; faint = "#783228"; intense = "#c0392b"; };
      green   = { normal = "#11d116"; faint = "#17a262"; intense = "#1cdc9a"; };
      yellow  = { normal = "#f67400"; faint = "#b65619"; intense = "#fdbc4b"; };
      blue    = { normal = "#1d99f3"; faint = "#1b668f"; intense = "#3daee9"; };
      magenta = { normal = "#9b59b6"; faint = "#614a73"; intense = "#8e44ad"; };
      cyan    = { normal = "#1abc9c"; faint = "#186c60"; intense = "#16a085"; };
      white   = { normal = "#fcfcfc"; faint = "#63686d"; intense = "#ffffff"; };
    };

    opacity = 0.7;
    blur = true;
    fontSize = 14;
  };

  # Plasma crops them to the largest monitor, Stilra to each one.
  wallpapers = ./Wallpapers;
}
