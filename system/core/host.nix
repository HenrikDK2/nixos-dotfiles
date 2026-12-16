{ config, lib, ... }:

let
  inherit (lib) mkOption types;
in
{
  # Facts about the machine. Shared modules read these instead of assuming
  # this desktop's hardware; each host sets its own values.
  options.host = {
    name = mkOption {
      type = types.str;
      default = "nixos";
      description = "Hostname, also the flake's nixosConfigurations attribute.";
    };

    primaryUser = mkOption {
      type = types.str;
      default = lib.head (lib.attrNames config.accounts ++ [ "root" ]);
      defaultText = "the first account";
      description = "Owner of the dotfiles checkout, used by updates and rebuild tools.";
    };

    flakeDir = mkOption {
      type = types.str;
      default = "${config.users.users.${config.host.primaryUser}.home}/nixos";
      defaultText = "~/nixos of the primary user";
      description = "Path of the dotfiles checkout.";
    };

    gpus = mkOption {
      type = types.listOf (types.enum [ "amd" "intel" "nvidia" ]);
      default = [ ];
      description = "GPU vendors in this machine; enables their vendor-specific settings.";
    };

    formFactor = mkOption {
      type = types.enum [ "desktop" "laptop" ];
      default = "desktop";
      description = "Laptops keep power saving and only upgrade on AC power.";
    };

    bluetooth = mkOption {
      type = types.bool;
      default = config.host.formFactor == "laptop";
      defaultText = "true on laptops";
      description = "Whether to keep Bluetooth enabled.";
    };

    displayScale = mkOption {
      type = types.number;
      default = 1.0;
      description = "Output scale of the desktop.";
    };

    buildCores = mkOption {
      type = types.ints.unsigned;
      default = 4;
      description = ''
        Threads per local Nix build (nix.settings.cores), with two builds in
        parallel. Nix's 0 ("all") counts every CPU and ignores the CPUs the
        build slice may use, so this is set per host from its CPUs and RAM.
      '';
    };

    scx = {
      enable = lib.mkEnableOption "a sched_ext CPU scheduler (benchmark before enabling)";
      scheduler = mkOption {
        type = types.str;
        default = "scx_lavd";
        description = "sched_ext scheduler scx_loader starts (services.scx-loader.config.default_sched).";
      };
    };
  };
}
