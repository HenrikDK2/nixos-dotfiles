{ config, pkgs, ... }:

# nix-session: use a flake package in every terminal until reboot. See script.sh.

let
  nix-session = pkgs.writeShellApplication {
    name = "nix-session";

    runtimeInputs = [
      config.nix.package
      pkgs.coreutils
    ];

    text = builtins.readFile ./script.sh;
  };
in
{
  environment.systemPackages = [ nix-session ];

  # First in PATH to win over installed versions; added before it exists so
  # open terminals pick up later additions.
  programs.fish.shellInit = ''
    if set -q XDG_RUNTIME_DIR; and not contains -- $XDG_RUNTIME_DIR/nix-session/bin $PATH
        set -gx PATH $XDG_RUNTIME_DIR/nix-session/bin $PATH
    end
  '';

  programs.bash.interactiveShellInit = ''
    if [ -n "''${XDG_RUNTIME_DIR-}" ]; then
      case ":$PATH:" in
        *":$XDG_RUNTIME_DIR/nix-session/bin:"*) ;;
        *) PATH="$XDG_RUNTIME_DIR/nix-session/bin:$PATH" ;;
      esac
    fi
  '';
}
