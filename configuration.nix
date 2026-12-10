{ inputs, ... }:

let
  # "stilra", "plasma" or "cosmic": home/profiles/<name>/
  profile = "stilra";
in
{
  imports = [
    ./system/audio.nix
    ./system/boot.nix
    ./system/gaming.nix
    ./system/gpu.nix
    ./system/graphical.nix
    ./system/locale.nix
    ./system/network.nix
    ./system/nix.nix
    ./system/nix-session
    ./system/shell.nix
    ./system/udev.nix
    ./system/users.nix

    ./system/performance/kernel-trim.nix
    ./system/performance/latency.nix
    ./system/performance/swap.nix
    ./system/performance/system-tuning.nix

    ./services/auto-update
    ./services/gameboost
    ./services/maintenance.nix

    ./home/profiles/${profile}/system.nix
  ];

  nixpkgs.overlays = [
    (final: prev: { discord = prev.discord.override { withTTS = false; }; })
  ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    extraSpecialArgs = { inherit inputs; };
    users.henrik.imports = [ ./home ./home/profiles/${profile} ];
  };
}
