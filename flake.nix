{
  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    # Follows our nixpkgs; its kernel and Look keep their own pinned nixpkgs.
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

  outputs = inputs@{ nixpkgs, ... }:
    let
      lib = nixpkgs.lib;
      helpers = import ./internal/lib { inherit lib; };
    in
    {
      # Imports every module under modules/ and internal/modules/; each enables
      # itself from dotfiles.*.
      nixosConfigurations.nixos = lib.nixosSystem {
        specialArgs = { inherit inputs helpers; };
        modules = [
          /etc/nixos/hardware-configuration.nix
          { dotfiles = import ./settings.nix; }
        ] ++ helpers.modules.system;
      };

      # VM tests: nix build .#checks.x86_64-linux.gameboost -L
      checks.x86_64-linux.gameboost =
        import ./internal/tests/gameboost-vm.nix { pkgs = nixpkgs.legacyPackages.x86_64-linux; };
    };
}
