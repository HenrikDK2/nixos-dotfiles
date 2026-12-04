# Home Manager side of the dotfiles options, plus what every user gets.
{ config, lib, osConfig, pkgs, ... }:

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

  # HM's xdg.mime installs all of shared-mime-info and recompiles its
  # freedesktop.org.xml into every home-manager-path (about 1050 files,
  # ~0.28 s CPU per build). NixOS already builds the same database in
  # system-path, and Qt and GLib search both, so each MIME lookup did the
  # work twice. Hand HM only the update-mime-database binary: XML that a
  # home package ships is still compiled, update-desktop-database still
  # writes mimeinfo.cache (GLib's app associations need it, so keep
  # xdg.mime.enable on), and the base types come from system-path.
  config.xdg.mime.sharedMimeInfoPackage = lib.mkIf osConfig.xdg.mime.enable (
    pkgs.runCommandLocal "update-mime-database-${pkgs.shared-mime-info.version}"
      { meta.mainProgram = "update-mime-database"; }
      ''
        mkdir -p $out/bin
        ln -s ${lib.getExe pkgs.shared-mime-info} $out/bin/update-mime-database
      ''
  );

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
