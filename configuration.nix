{ inputs, importAll, ... }:

let
  # "stilra", "plasma" or "cosmic": home/profiles/<name>/
  profile = "stilra";
in
{
  imports = importAll ./system ++ [ ./home/profiles/${profile}/system.nix ];

  nixpkgs.overlays = [
    (final: prev: { discord = prev.discord.override { withTTS = false; }; })
  ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    extraSpecialArgs = { inherit inputs importAll; };
    users.henrik.imports = [ ./home ./home/profiles/${profile} ];
  };
}
