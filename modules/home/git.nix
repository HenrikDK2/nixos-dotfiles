{ config, lib, ... }:

let
  inherit (config.dotfiles) git;
in
{
  programs.git = {
    enable = true;

    # Identity only when settings.nix gives one: a user without it gets no
    # user.name/email rather than an empty one.
    settings = lib.optionalAttrs (git.name != null) { user.name = git.name; }
      // lib.optionalAttrs (git.email != null) { user.email = git.email; }
      // {
        init.defaultBranch = "main";
        push.autoSetupRemote = true;
        pull.rebase = true;
      };
  };
}
