{
  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    # Only its lib is used here (its overlay and tuning helpers), so it reads
    # this flake's nixpkgs instead of fetching a whole nixpkgs of its own on
    # every update. The kernel and lookapp keep their pinned nixpkgs, so the
    # built system and its binary cache hits are unchanged.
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

  outputs = inputs@{ nixpkgs, nixos-x86-64-v3-repo, home-manager, plasma-manager, ... }:
    let
      lib = nixpkgs.lib;
      helpers = import ./lib { inherit lib; };

      # Every module under modules/, split into NixOS and Home Manager ones.
      # Each module switches itself on from the dotfiles.* options, so all of
      # them are always imported.
      modules = helpers.importModules ./modules;
    in
    {
      nixosConfigurations.nixos = lib.nixosSystem {
        specialArgs = { inherit inputs helpers; };

        modules = [
          /etc/nixos/hardware-configuration.nix
          { dotfiles = import ./settings.nix; }
          nixos-x86-64-v3-repo.nixosModules.default
          home-manager.nixosModules.home-manager
          {
            home-manager = {
              useGlobalPkgs = true;
              useUserPackages = true;
              backupFileExtension = "backup";
              extraSpecialArgs = { inherit inputs helpers; };

              # Loaded for every user so its options always exist; it does
              # nothing unless programs.plasma.enable is set.
              sharedModules = [ plasma-manager.homeModules.plasma-manager ] ++ modules.home;
            };
          }
        ] ++ modules.system;
      };

      # VM tests: nix build .#checks.x86_64-linux.gameboost -L
      checks.x86_64-linux.gameboost =
        import ./tests/gameboost-vm.nix { pkgs = nixpkgs.legacyPackages.x86_64-linux; };
    };
}
