{ config, lib, pkgs, inputs, importAll, ... }:

let
  profilesDir = ../../home/profiles;
  profileNames = lib.attrNames (lib.filterAttrs (_: type: type == "directory") (builtins.readDir profilesDir));

  zerotierAccounts = lib.filter (a: a.zerotier.enable) (lib.attrValues config.accounts);

  zerotierAutoStart = lib.any (a: a.zerotier.autoStart) zerotierAccounts;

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
        smb.enable = lib.mkEnableOption "the SMB server for this account; folders are shared on demand and none is created automatically";
        zerotier = {
          enable = lib.mkEnableOption "the system-wide ZeroTier service for this account";
          autoStart = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Start ZeroTier at boot. When false for every ZeroTier account, it stays installed
              but must be started manually with `systemctl start zerotierone`.
            '';
          };
          networks = lib.mkOption {
            type = lib.types.listOf (lib.types.strMatching "[0-9a-fA-F]{16}");
            default = [ ];
            example = [ "0123456789abcdef" ];
            description = ''
              ZeroTier network IDs to join when this account enables ZeroTier.
              Networks from all enabled accounts are shared by the whole machine.
            '';
          };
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

    services.zerotierone = lib.mkIf (zerotierAccounts != [ ]) {
      enable = true;
      joinNetworks = lib.unique (map lib.toLower (lib.concatMap (a: a.zerotier.networks) zerotierAccounts));
    };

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
      config.home-manager.users
    // lib.optionalAttrs (zerotierAccounts != [ ] && !zerotierAutoStart) {
      zerotierone.wantedBy = lib.mkForce [ ];
    };
  };
}

