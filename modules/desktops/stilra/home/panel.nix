{ host, lib, ... }:

lib.mkIf host.isStilra {
  programs.stilra.settings.panel = {
    enabled = true;
    dock = [ "Alacritty" "firefox" "files" ];
  };
}
