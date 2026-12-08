# Home Manager; every HM module under modules/ is shared by all users.
{ helpers, inputs, ... }:

{
  imports = [ inputs.home-manager.nixosModules.home-manager ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    extraSpecialArgs = { inherit inputs helpers; };

    # Always loaded so its options exist; inert without programs.plasma.enable.
    sharedModules = [ inputs.plasma-manager.homeModules.plasma-manager ]
      ++ (helpers.importModules ../.).home;
  };
}
