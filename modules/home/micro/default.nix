{ pkgs, ... }:

{
  home.packages = [ pkgs.micro ];

  xdg.configFile."micro" = {
    source = ./files/micro;
    recursive = true;
  };
}
