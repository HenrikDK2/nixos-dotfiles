{ config, pkgs, ... }:

{
  users.defaultUserShell = pkgs.fish;
  programs.fish = {
    enable = true;

    # Translate the NixOS shell-init files to fish at build time, instead of
    # starting bash (foreign-env) twice in every new shell.
    useBabelfish = true;

    shellAliases = {
      # Works from any directory: the checkout is dotfiles.flakeDir.
      # --no-reexec: see modules/services/auto-update/default.nix.
      nix-switch = "sudo nixos-rebuild switch --impure --no-reexec --flake ${config.dotfiles.flakeDir}#nixos";
    };

    interactiveShellInit = ''
      set fish_greeting
      stty lnext ""

      # fish runs uname(1) once in every interactive shell to fill this cache
      # variable (__fish_uname); the kernel name is known at build time.
      set -q __fish_uname; or set -g __fish_uname ${pkgs.stdenv.hostPlatform.uname.system}

      # fish_git_prompt runs `git rev-parse` on every prompt, even far from any
      # repository, unless __fish_git_prompt_ready (a fish hook) fails. Fail
      # only when git could not find a repository either: builtins only, no
      # fork, walking the physical path up to / as git does. GIT_DIR,
      # GIT_WORK_TREE, GIT_COMMON_DIR or GIT_OBJECT_DIRECTORY, a .git
      # file/dir/link or a git dir (HEAD + objects or commondir) on the way
      # keeps today's behaviour (HEAD may be a dangling symlink, as git
      # allows). Known limit: an inherited $PWD naming a bind-mount alias of
      # the real cwd is walked instead of the real path. A user's own hook
      # (~/.config/fish/functions, conf.d) is loaded first and wins.
      if not functions -q __fish_git_prompt_ready
          function __fish_git_prompt_ready
              set -q GIT_DIR; or set -q GIT_WORK_TREE; or set -q GIT_COMMON_DIR; or set -q GIT_OBJECT_DIRECTORY; and return 0
              set -l d (path resolve -- $PWD)
              # $PWD only changes on cd: if the directory (or a parent) was
              # renamed or moved since, it no longer names the real cwd that
              # git looks from, so let git decide.
              test -n "$d"; and test . -ef $d; or return 0
              while true
                  test -e $d/.git; or test -L $d/.git; and return 0
                  test -e $d/HEAD; or test -L $d/HEAD; and test -d $d/objects -o -e $d/commondir; and return 0
                  test "$d" = /; and return 1
                  set d (path dirname -- $d)
              end
          end
      end
    '';
  };
}
