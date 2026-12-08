# Packages not straight from nixpkgs; modules get them as `flakePkgs`.
{ pkgs, inputs }:

let
  system = pkgs.stdenv.hostPlatform.system;

  # Overlay applied to a copy of pkgs so the rest of the system doesn't see it.
  v3 = pkgs.extend inputs.nixos-x86-64-v3-repo.overlays.default;
in
{
  discord = pkgs.callPackage ./discord.nix { };
  monaspace-argon-nf = pkgs.callPackage ./monaspace-argon-nf.nix { };
  unrar = pkgs.callPackage ./unrar.nix { };

  # x86-64-v3 (AVX2: Haswell / Zen 1+) builds, cached (internal/modules/x86-64-v3.nix).
  inherit (v3)
    linux-cachyos-latest-lto-x86_64-v3  # kernel package set
    mesa-x86_64-v3
    proton-cachyos-x86_64-v3
    lookapp-lto-x86_64-v3;

  # github:HenrikDK2/Stilra
  inherit (inputs.stilra.packages.${system}) sunity-cursors;
}
