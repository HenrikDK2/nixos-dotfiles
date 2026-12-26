{
  inputs = {
    # Keep the desktop modules and overlay on the same inputs as the
    # package repo's Cachix builds. Override the nested input for development.
    nixos-x86-64-v3-repo.url = "github:HenrikDK2/nixos-x86-64-v3-repo";
    nixpkgs.follows = "nixos-x86-64-v3-repo/nixpkgs";
    stilra.follows = "nixos-x86-64-v3-repo/stilra";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    agent-harness = {
      url = "github:HenrikDK2/agent-harness";
      flake = false;
    };
  };

  outputs = inputs@{ nixpkgs, nixos-x86-64-v3-repo, home-manager, ... }:
    let
      inherit (nixpkgs) lib;
      importAll = import ./lib/import-all.nix lib;

      mkHost = hardware: modules: lib.nixosSystem {
        specialArgs = { inherit inputs importAll; };
        modules = [
          hardware
          nixos-x86-64-v3-repo.nixosModules.default
          home-manager.nixosModules.home-manager
        ] ++ modules;
      };

      ci = mkHost ./hosts/ci.nix [ ./configuration.nix ];
    in
    {
      nixosConfigurations = {
        nixos = mkHost /etc/nixos/hardware-configuration.nix [ ./configuration.nix ];

        # This desktop's configuration with stand-in hardware, built by CI.
        inherit ci;

        example-laptop = mkHost ./hosts/example-laptop.nix [ ];
      };

      # Packages CI builds and pushes to Cachix, with their licences checked
      # (see system/core/cache.nix).
      cachePackages = ci.config.cache.report;
    };
}
