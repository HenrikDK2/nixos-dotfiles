{ inputs, importAll, ... }:

let
  lib = inputs.nixpkgs.lib;

  # profile: "stilra", "plasma" or "cosmic", a folder in home/profiles/
  users.henrik = {
    profile = "stilra";
    initialPassword = "1234";
    groups = [ "networkmanager" "wheel" ];
    git = {
      name = "HenrikDK2";
      email = "30632653+HenrikDK2@users.noreply.github.com";
    };
  };

  profiles = lib.unique (lib.mapAttrsToList (_: u: u.profile) users);
in
{
  imports = importAll ./system ++ map (p: ./home/profiles/${p}/system.nix) profiles;

  users.users = lib.mapAttrs
    (_: u: {
      isNormalUser = true;
      initialPassword = u.initialPassword;
      extraGroups = u.groups;
    })
    users;

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    extraSpecialArgs = { inherit inputs importAll; };

    users = lib.mapAttrs
      (_: u: {
        imports = [ ./home ./home/profiles/${u.profile} ];
        programs.git.settings.user = u.git;
      })
      users;
  };

  nixpkgs.overlays = [
    (final: prev: { discord = prev.discord.override { withTTS = false; }; })
  ];
}
