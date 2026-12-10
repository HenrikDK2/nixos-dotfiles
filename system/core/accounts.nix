{ config, lib, pkgs, inputs, importAll, ... }:

let
  profilesDir = ../../home/profiles;
  profileNames = lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir profilesDir));

  nullOr = type: lib.mkOption { type = lib.types.nullOr type; default = null; };
in
{
  imports = map (name: profilesDir + "/${name}/system.nix") profileNames;

  options.accounts = lib.mkOption {
    description = "Users: each gets a system account and a Home Manager setup.";
    default = { };
    type = lib.types.attrsOf (lib.types.submodule {
      options = {
        profile = lib.mkOption {
          type = lib.types.enum profileNames;
          description = "Desktop and home setup: a folder in home/profiles/.";
        };
        initialPassword = nullOr lib.types.str;
        groups = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
        git = {
          name = nullOr lib.types.str;
          email = nullOr lib.types.str;
        };
      };
    });
  };

  options.profiles = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    readOnly = true;
    description = "Profiles in use; each profile's system.nix applies only when listed.";
  };

  config = {
    profiles = lib.unique (lib.mapAttrsToList (_: a: a.profile) config.accounts);

    users.users = lib.mapAttrs
      (_: a: {
        isNormalUser = true;
        initialPassword = a.initialPassword;
        extraGroups = a.groups;
      })
      config.accounts;

    home-manager = {
      useGlobalPkgs = true;
      useUserPackages = true;
      backupFileExtension = "backup";
      extraSpecialArgs = { inherit inputs importAll; };

      users = lib.mapAttrs
        (_: a: {
          imports = [ ../../home (profilesDir + "/${a.profile}") ];
          programs.git.settings.user = lib.filterAttrs (_: v: v != null) a.git;
        })
        config.accounts;
    };

    # Activate Home Manager at boot only when the generation changed, so login does not wait for it.
    systemd.services = lib.mapAttrs'
      (name: user: lib.nameValuePair "home-manager-${name}" {
        serviceConfig.ExecCondition = "${pkgs.writeShellScript "hm-generation-changed" ''
          [ "$(readlink -f "''${XDG_STATE_HOME:-$HOME/.local/state}/home-manager/gcroots/current-home" 2>/dev/null)" != ${user.home.activationPackage} ]
        ''}";
      })
      config.home-manager.users;
  };
}
