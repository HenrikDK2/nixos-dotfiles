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
        `user.has "<bundle>"` (modules/internal/home/user.nix).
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
        (autostart/<key>.desktop, systemd unit app-<key>@autostart.service)
        and, when Stilra is selected, the Stilra app block. Turned into
        desktop entries or Stilra settings by modules/internal/home/autostart.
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
          minimizedFlag = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "--start-minimized";
            description = ''
              Argument that starts the app minimised to the tray. Added on
              Plasma and COSMIC; Stilra opens the window on its workspace
              instead (see workspace).
            '';
          };
          discardOutput = mkOption {
            type = types.bool;
            default = false;
            description = "Send the app's stdout and stderr to /dev/null.";
          };

          # Where the window opens. Only Stilra uses these.
          workspace = mkOption {
            type = types.nullOr types.ints.positive;
            default = null;
            description = "Workspace the window opens on, without switching to it.";
          };
          tileSlot = mkOption {
            type = types.nullOr types.ints.positive;
            default = null;
            description = "Numbered tile reserved for the window on that workspace.";
          };
          windowIds = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "Steam" ];
            description = ''
              Other app ids or X11 classes its windows use (the key is the
              first). They open in the same place.
            '';
          };
        };
      });
    };
  };
}
