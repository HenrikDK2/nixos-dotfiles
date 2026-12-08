# Home Manager as a NixOS module. Every Home Manager module under modules/
# (a path with a `home` folder in it, or a file named home.nix) is shared by
# all users; each one switches itself on from host and user.
{ helpers, inputs, ... }:

{
  imports = [ inputs.home-manager.nixosModules.home-manager ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    extraSpecialArgs = { inherit inputs helpers; };

    # plasma-manager is loaded for every user so its options always exist; it
    # does nothing unless programs.plasma.enable is set.
    sharedModules = [ inputs.plasma-manager.homeModules.plasma-manager ]
      ++ (helpers.importModules ../.).home;
  };
}
