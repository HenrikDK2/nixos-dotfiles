{ config, lib, ... }:

let
  inherit (config.dotfiles) git;
in
{
  programs.git = {
    enable = true;

    settings = lib.mkMerge [
      {
        init.defaultBranch = "main";
        push.autoSetupRemote = true;
        pull.rebase = true;
      }

      # Identity only when settings.nix gives one: a user without it gets no
      # user.name/email rather than an empty one.
      (lib.mkIf (git.name != null) { user.name = git.name; })
      (lib.mkIf (git.email != null) { user.email = git.email; })
    ];
  };
}
