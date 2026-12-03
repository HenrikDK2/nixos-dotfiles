# Home Manager side of the dotfiles options, plus what every user gets.
{ config, lib, osConfig, ... }:

let
  inherit (lib) mkOption types;
  user = osConfig.dotfiles.users.${config.home.username} or { };
in
{
  imports = [
    ./systemd.nix
    ./firefox.nix
    ./git.nix
    ./micro
    ./fastfetch
  ];

  options.dotfiles = {
    bundles = mkOption {
      type = types.listOf types.str;
      default = user.bundles or [ ];
      defaultText = lib.literalMD "this user's `bundles` from settings.nix";
      description = ''
        This user's feature bundles. Feature modules check it with
        `lib.elem "<bundle>" config.dotfiles.bundles`.
      '';
    };

    git = {
      name = mkOption {
        type = types.nullOr types.str;
        default = user.git.name or null;
        description = "git user.name.";
      };
      email = mkOption {
        type = types.nullOr types.str;
        default = user.git.email or null;
        description = "git user.email.";
      };
    };

    autostart = mkOption {
      description = ''
        Apps started at login, by key. The key names the XDG autostart entry
        (autostart/<key>.desktop, systemd unit app-<key>@autostart.service).
        Rendered for the active desktop by desktops/common/home/autostart.nix.
      '';
      default = { };
      type = types.attrsOf (types.submodule {
        options = {
          name = mkOption {
            type = types.str;
            description = "Display name (Name= in the .desktop entry).";
          };
          exec = mkOption {
            type = types.str;
            description = "Command line to run.";
          };
          delay = mkOption {
            type = types.ints.unsigned;
            default = 3;
            description = "Seconds to wait first, so the panel's tray exists.";
          };
          onlyOnAC = mkOption {
            type = types.bool;
            default = false;
            description = "On laptops, skip it when logging in on battery.";
          };
        };
      });
    };
  };
}
