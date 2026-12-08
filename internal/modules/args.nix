# Arguments for every NixOS and Home Manager module:
#   host       isStilra, isLaptop, gpu, scale, ... (internal/lib/default.nix hostFacts)
#   flakePkgs  non-nixpkgs packages (internal/packages/default.nix)
#   theme      colours and wallpapers (modules/desktops/common/files/theme.nix)
# Home Manager modules also get `user` (internal/modules/home/user.nix).
{ config, helpers, inputs, pkgs, ... }:

let
  host = helpers.hostFacts config.dotfiles;
  flakePkgs = import ../packages { inherit inputs pkgs; };
  theme = import ../../modules/desktops/common/files/theme.nix;
in
{
  _module.args = { inherit host flakePkgs theme; };
  home-manager.extraSpecialArgs = { inherit host flakePkgs theme; };
}
