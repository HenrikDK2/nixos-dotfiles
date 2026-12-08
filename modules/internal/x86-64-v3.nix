# What nixos-x86-64-v3-repo's own NixOS module sets up, minus its overlay:
# the binary cache for its packages, and the Home Manager module for Look
# (desktops/plasma/home/lookapp.nix). The packages themselves come from
# flakePkgs (packages/default.nix).
{ inputs, ... }:

{
  nix.settings = {
    extra-substituters = [ "https://nixos-x86-64-v3-repo.cachix.org" ];
    extra-trusted-public-keys = [
      "nixos-x86-64-v3-repo.cachix.org-1:5cNXpGpvFb1eY+WXd9Sm8wdBlU84lhyy8AWI5F1ySJs="
    ];
  };

  home-manager.sharedModules = [ inputs.nixos-x86-64-v3-repo.inputs.lookapp.homeModules.default ];
}
