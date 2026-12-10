{ inputs, pkgs, ... }:

{
  imports = [
    ./modules/audio.nix
    ./modules/boot.nix
    ./modules/desktop.nix
    ./modules/gaming.nix
    ./modules/gpu.nix
    ./modules/locale.nix
    ./modules/network.nix
    ./modules/nix.nix
    ./modules/nix-session
    ./modules/shell.nix
    ./modules/stilra.nix
    ./modules/udev.nix
    ./modules/users.nix

    ./modules/performance/kernel-trim.nix
    ./modules/performance/latency.nix
    ./modules/performance/swap.nix
    ./modules/performance/system-tuning.nix

    ./modules/services/auto-update
    ./modules/services/gameboost
    ./modules/services/maintenance.nix
  ];

  nixpkgs.overlays = [
    (final: prev: { discord = prev.discord.override { withTTS = false; }; })
  ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    extraSpecialArgs = { inherit inputs; };
    users.henrik = import ./home;
  };
}
