# Every dotfiles.* option. settings.nix sets the public ones as plain data
# (flake.nix: `{ dotfiles = import ./settings.nix; }`), so a misspelt key or
# bundle name is an evaluation error instead of being ignored.
#
# The internal options are detected or derived. They are not meant for
# settings.nix, but can be pinned there if detection is ever wrong.
{ config, lib, helpers, ... }:

let
  inherit (lib) mkOption types;
  cfg = config.dotfiles;

  bundles = [ "gaming" "development" "media" "communication" "downloads" ];

  user = types.submodule {
    options = {
      initialPassword = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Password for the first login only, when the account is created.
          Set the real one with `passwd` afterwards; later changes here have
          no effect on an existing account.
        '';
      };

      groups = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "networkmanager" "wheel" ];
        description = "Extra groups (wheel for sudo).";
      };

      git = {
        name = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "git user.name.";
        };
        email = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "git user.email.";
        };
      };

      bundles = mkOption {
        type = types.listOf (types.enum bundles);
        default = [ ];
        example = [ "gaming" "development" ];
        description = ''
          Feature bundles for this user: ${lib.concatStringsSep ", " bundles}.
          A bundle's system side (e.g. 32-bit graphics for gaming) is turned
          on when any user has it.
        '';
      };

      homeStateVersion = mkOption {
        type = types.str;
        default = "26.05";
        internal = true;
        description = "home.stateVersion: the Home Manager release this user started on.";
      };
    };
  };
in
{
  options.dotfiles = {
    desktop = mkOption {
      type = types.enum [ "stilra" "plasma" "cosmic" ];
      default = "stilra";
      description = "The desktop environment.";
    };

    users = mkOption {
      type = types.attrsOf user;
      default = { };
      description = "Users of this system, by login name.";
    };

    display.scale = mkOption {
      type = types.nullOr (types.numbers.between 0.5 4.0);
      default = null;
      example = 1.25;
      description = ''
        Display scale for every monitor. Stilra defaults to 1.15. Plasma's
        default is worked out at login from each monitor's native pixel count,
        linearly, never below 1.0 and rounded to the nearest 0.05.
        2560x1440 (3.7 MP) and smaller is 1.0,
        5120x1440 (7.4 MP) is 1.15, 3840x2160 (8.3 MP) is 1.2.
      '';
    };

    hardware = {
      formFactor = mkOption {
        type = types.enum [ "desktop" "laptop" ];
        default = if helpers.isLaptop then "laptop" else "desktop";
        defaultText = lib.literalMD "`laptop` when a battery is present at build time";
        internal = true;
        description = "Detected at build time from /sys/class/power_supply.";
      };

      gpu = mkOption {
        type = types.listOf (types.enum [ "amd" "nvidia" "intel" ]);
        default = helpers.gpu;
        defaultText = lib.literalMD "vendors whose kernel driver has a GPU bound at build time";
        internal = true;
        description = ''
          GPU vendors. Detected at build time from the loaded kernel drivers
          (amdgpu/radeon, nvidia/nouveau, i915/xe). Hybrid laptops list both.
        '';
      };

      nvidiaLegacy = mkOption {
        type = types.bool;
        default = false;
        internal = true;
        description = ''
          NVIDIA GTX 900/1000 series or Titan V (Maxwell, Pascal, Volta): the
          580 legacy driver with its closed kernel module. The current driver
          no longer supports them; newer cards (GTX 16xx/RTX 20xx and later)
          use its open kernel module, which RTX 50xx requires. Can't be
          detected (Nix can't read the PCI device ID), so pin it in
          settings.nix for such a card.
        '';
      };
    };

    features = lib.genAttrs bundles (name: {
      enable = mkOption {
        type = types.bool;
        default = lib.any (u: lib.elem name u.bundles) (lib.attrValues cfg.users);
        defaultText = lib.literalMD "true when any user has the `${name}` bundle";
        internal = true;
        description = "The system side of the ${name} bundle.";
      };
    });

    flakeDir = mkOption {
      type = types.str;
      # The first that is a checkout of this flake (same flake.nix): the
      # directory the rebuild runs from; the running system's flakeDir
      # (/etc/dotfiles/flake-dir), so a rebuild from anywhere keeps it; ~/nixos
      # (the README clone path) of the sudo user, then of each user. Another
      # flake's directory never matches.
      default =
        let
          previous = "/etc/dotfiles/flake-dir";
          users = lib.attrNames cfg.users;
        in
        helpers.findCheckout {
          flakeNix = ../flake.nix;
          candidates =
            [ (builtins.getEnv "PWD") ]
            ++ lib.optional (!lib.inPureEvalMode && builtins.pathExists previous)
              (lib.trim (builtins.readFile previous))
            ++ map (u: "/home/${u}/nixos")
              (lib.optional (builtins.getEnv "SUDO_USER" != "") (builtins.getEnv "SUDO_USER") ++ users);
          fallback = "/home/${lib.head (users ++ [ "root" ])}/nixos";
        };
      defaultText = lib.literalMD "the checkout the rebuild runs from, else the running system's, else `~/nixos` of the sudo user or a listed user";
      internal = true;
      description = "Where the flake checkout lives (used by auto-update and the nix-switch alias).";
    };
  };

  # Read back by the flakeDir default at the next rebuild.
  config.environment.etc."dotfiles/flake-dir".text = cfg.flakeDir;

  config.warnings = lib.optional (cfg.hardware.gpu == [ ]) ''
    dotfiles: no GPU driver was detected at build time, so no vendor-specific
    graphics settings are applied. If this machine has a GPU, set
    `hardware.gpu = [ "amd" ];` (or "nvidia"/"intel") in settings.nix.
  '';
}
