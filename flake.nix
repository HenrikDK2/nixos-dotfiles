{
  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    # The kernel and lookapp keep their pinned nixpkgs, so binary cache hits are unchanged.
    nixos-x86-64-v3-repo = {
      url = "github:HenrikDK2/nixos-x86-64-v3-repo";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.nix-cachyos-kernel.inputs.flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
    };

    stilra = {
      url = "github:HenrikDK2/Stilra";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
  };

  outputs = inputs@{ nixpkgs, nixos-x86-64-v3-repo, home-manager, ... }:
    let
      importAll = import ./lib/import-all.nix nixpkgs.lib;
    in
    {
      nixosConfigurations.nixos = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs importAll; };
        modules = [
          /etc/nixos/hardware-configuration.nix
          nixos-x86-64-v3-repo.nixosModules.default
          home-manager.nixosModules.home-manager
          ./configuration.nix
        ];
      };

      # VM tests: nix build .#checks.x86_64-linux.gameboost -L
      checks.x86_64-linux.gameboost =
        import ./tests/gameboost-vm.nix { pkgs = nixpkgs.legacyPackages.x86_64-linux; };
    };
}
