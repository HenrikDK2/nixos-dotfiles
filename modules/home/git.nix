{ config, ... }:

{
  programs.git = {
    enable = true;

    settings = {
      user.name = config.dotfiles.git.name;
      user.email = config.dotfiles.git.email;

      init.defaultBranch = "main";
      push.autoSetupRemote = true;
      pull.rebase = true;
    };
  };
}
