{ lib, pkgs, config, ... }:

let
  rebuildSycocaIfChanged = ''
    cache="''${XDG_CACHE_HOME:-$HOME/.cache}"
    # Shell builtins only (the subshell forks but execs nothing); readlink
    # resolves the path if cd can't.
    current="$(cd -P /run/current-system 2>/dev/null && pwd -P ||
      readlink -f /run/current-system)"
    { stored="$(< "$cache/nixos-ksycoca-system")"; } 2>/dev/null || stored=
    if [ "$stored" != "$current" ]; then
      rm -fv "$cache/ksycoca"*
      mkdir -p "$cache"
      printf '%s\n' "$current" > "$cache/nixos-ksycoca-system"
    fi
  '';
in
lib.mkIf (lib.elem "plasma" config.profiles) {
  systemd.services.gameboost.environment.GAMEBOOST_DESKTOP = "plasma";

  system.userActivationScripts.rebuildSycoca = lib.mkForce rebuildSycocaIfChanged;
  systemd.user.services.nixos-rebuild-sycoca.script = lib.mkForce rebuildSycocaIfChanged;

  systemd.user.services = {
    plasma-restoresession.enable = false;
    kunifiedpush-distributor.enable = false;
    plasma-gmenudbusmenuproxy.enable = false;
    plasma-kaccess.enable = false;
    kde-baloo.enable = false;
    plasma-startupsound.enable = false;
    plasma-ksplash.enable = false;
    plasma-krunner.enable = false;
    drkonqi-coredump-pickup.enable = false;
    drkonqi-coredump-cleanup.enable = false;
  };
  systemd.user.sockets.drkonqi-coredump-launcher.enable = false;
  systemd.user.paths.drkonqi-sentry-postman.enable = false;
  systemd.user.timers = {
    drkonqi-sentry-postman.enable = false;
    drkonqi-coredump-cleanup.enable = false;
  };

  systemd.user.units = {
    "plasma-powerdevil.service" = {
      overrideStrategy = "asDropin";
      text = ''
        [Service]
        Environment=POWERDEVIL_NO_DDCUTIL=1
      '';
    };

    "plasma-dolphin.service" = {
      overrideStrategy = "asDropin";
      text = ''
        [Service]
        ExecStart=
        ExecStart=${pkgs.coreutils}/bin/timeout -k 30s 15m ${pkgs.kdePackages.dolphin}/bin/dolphin --daemon
        SuccessExitStatus=124
      '';
    };
  };

  services = {
    colord.enable = false;
    geoclue2.enable = false;

    desktopManager.plasma6.enable = true;
    desktopManager.plasma6.enableQt5Integration = false;
    displayManager.plasma-login-manager.enable = true;
  };

  programs.kde-pim.enable = false;

  environment = {
    plasma6.excludePackages = with pkgs.kdePackages; [
      kate
      qrca
      discover
      krdp
      elisa
      khelpcenter
      plasma-keyboard
      qtvirtualkeyboard
      plasma-browser-integration
    ];
  };
}
