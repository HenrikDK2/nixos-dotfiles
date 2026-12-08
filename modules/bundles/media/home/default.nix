{ config, user, lib, ... }:

{
  imports = [ ./tidal-hifi.nix ];

  config = lib.mkIf (user.has "media") {
    programs.mpv = {
      enable = true;

      # GPU decoding where known to work, else software.
      config.hwdec = "auto-safe";
    };
  };
}
