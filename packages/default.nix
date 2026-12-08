# Every package that doesn't come straight from nixpkgs, in one place.
# Modules take them as the `flakePkgs` argument:
#
#   home.packages = [ flakePkgs.discord ];
#
# Anything else a module uses is plain nixpkgs (`pkgs.<name>`).
{ pkgs, inputs }:

let
  system = pkgs.stdenv.hostPlatform.system;

  # The x86-64-v3 builds are published as an overlay. It is applied here, to a
  # copy of pkgs, so nothing else in the system sees it.
  v3 = pkgs.extend inputs.nixos-x86-64-v3-repo.overlays.default;
in
{
  # Built from this folder.
  discord = pkgs.callPackage ./discord.nix { };
  monaspace-argon-nf = pkgs.callPackage ./monaspace-argon-nf.nix { };
  unrar = pkgs.callPackage ./unrar.nix { };

  # github:HenrikDK2/nixos-x86-64-v3-repo: compiled for x86-64-v3 CPUs
  # (AVX2: Haswell / Zen 1 and newer), with a binary cache
  # (modules/internal/x86-64-v3.nix).
  inherit (v3)
    linux-cachyos-latest-lto-x86_64-v3  # kernel package set
    mesa-x86_64-v3
    proton-cachyos-x86_64-v3
    lookapp-lto-x86_64-v3;

  # github:HenrikDK2/Stilra
  inherit (inputs.stilra.packages.${system}) sunity-cursors;
}
