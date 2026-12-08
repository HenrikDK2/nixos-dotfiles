# Extra arguments for every module, NixOS and Home Manager alike:
#
#   host       facts about this machine: host.isStilra, host.isLaptop,
#              host.gpu, host.scale (lib/default.nix, hostFacts)
#   flakePkgs  packages that don't come from nixpkgs (packages/default.nix)
#
# Home Manager modules also get `user` (internal/home/user.nix).
{ config, helpers, inputs, pkgs, ... }:

let
  host = helpers.hostFacts config.dotfiles;
  flakePkgs = import ../../packages { inherit inputs pkgs; };
in
{
  _module.args = { inherit host flakePkgs; };
  home-manager.extraSpecialArgs = { inherit host flakePkgs; };
}
