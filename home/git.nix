{ ... }:

{
  programs.git = {
    enable = true;

    settings = {
      init.defaultBranch = "main";
      push.autoSetupRemote = true;
      pull.rebase = true;
      user.name = "HenrikDK2";
      user.email = "30632653+HenrikDK2@users.noreply.github.com";
    };
  };
}
