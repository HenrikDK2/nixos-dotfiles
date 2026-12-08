# Extra arguments for every module, NixOS and Home Manager alike:
#
#   host       facts about this machine: host.isStilra, host.isLaptop,
#              host.gpu, host.scale (lib/default.nix, hostFacts)
#
# Home Manager modules also get `user` (internal/home/user.nix).
{ config, helpers, ... }:

let
  host = helpers.hostFacts config.dotfiles;
in
{
  _module.args = { inherit host; };
  home-manager.extraSpecialArgs = { inherit host; };
}
