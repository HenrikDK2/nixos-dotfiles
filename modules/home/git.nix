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

      # Unset, not empty, when settings.nix gives no identity.
      (lib.mkIf (git.name != null) { user.name = git.name; })
      (lib.mkIf (git.email != null) { user.email = git.email; })
    ];
  };
}
