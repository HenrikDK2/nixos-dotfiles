{ config, lib, ... }:

{
  imports = [ ./tidal-hifi.nix ];

  programs.mpv = {
    enable = true;

    config.hwdec = "auto-safe";
  };
}
