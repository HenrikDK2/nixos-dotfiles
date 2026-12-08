# nixos-x86-64-v3-repo's module minus its overlay: binary cache and Look's HM module.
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
