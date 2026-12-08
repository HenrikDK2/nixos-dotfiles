# `user` argument for HM modules, e.g. lib.mkIf (user.has "gaming") { ... }
{ config, lib, ... }:

{
  _module.args.user = {
    name = config.home.username;
    inherit (config.dotfiles) bundles;
    has = bundle: lib.elem bundle config.dotfiles.bundles;
  };
}
