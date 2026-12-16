{ config, lib, pkgs, ... }:

let
  inherit (lib) mkOption types;

  licenses = entry: lib.toList (if entry.license != null then entry.license else entry.package.meta.license or [ ]);

  # Fails closed: no licence, or any licence that does not allow
  # redistribution, keeps a package out of the public cache.
  redistributable = entry:
    entry.own || (licenses entry != [ ] && lib.all (l: l.redistributable or l.free or false) (licenses entry));

  homePackages = lib.concatMap (user: user.home.packages) (lib.attrValues config.home-manager.users);
  homePackage = name: lib.findFirst (p: lib.getName p == name) null homePackages;
in
{
  # Packages this configuration compiles that no public cache has. The
  # dotfiles CI (.github/workflows/cache.yml) builds the `ci` host and pushes
  # these to Cachix, so a switch never compiles them locally. nix-cache-miss
  # reports anything compiled that is missing here.
  options.cache = {
    packages = mkOption {
      default = { };
      type = types.attrsOf (types.submodule {
        options = {
          package = mkOption { type = types.package; };
          own = mkOption {
            type = types.bool;
            default = false;
            description = "Code from this repository, published by its owner.";
          };
          license = mkOption {
            type = types.nullOr (types.either types.attrs (types.listOf types.attrs));
            default = null;
            description = "Licence to check when the package's meta has none.";
          };
        };
      });
    };

    # Derivations NixOS modules compile internally, without a package to
    # register. Matched against the derivation name.
    internal = mkOption {
      type = types.listOf types.str;
      default = [ ];
    };

    report = mkOption {
      readOnly = true;
      description = "What CI pushes: derivation, outputs and whether it may be published.";
      default = {
        internal = config.cache.internal;
        packages = lib.mapAttrs
          (_: entry: {
            drvPath = entry.package.drvPath;
            outputs = map (out: entry.package.${out}.outPath)
              (lib.filter (out: out != "debug") (entry.package.outputs or [ "out" ]));
            redistributable = redistributable entry;
          })
          config.cache.packages;
      };
    };
  };

  config.cache = {
    packages = {
      # glibc's locale data has no meta.license; it is glibc's, LGPL-2.1+.
      glibc-locales = {
        package = config.i18n.glibcLocales;
        license = lib.licenses.lgpl21Plus;
      };

      steam-unwrapped.package = pkgs.steam-unwrapped;

      # tidal-hifi (MIT) pushes its unfreeRedistributable castlabs-electron.
      tidal-hifi.package = pkgs.tidal-hifi;
      castlabs-electron.package = pkgs.tidal-hifi.castlabs-electron;
    } // lib.optionalAttrs (homePackage "unrar" != null) {
      unrar.package = homePackage "unrar";
    };

    # NixOS's setuid wrappers, built from nixpkgs' wrapper.c (MIT).
    internal = [ "^security-wrapper-.*-unknown-linux-musl$" ];
  };
}
