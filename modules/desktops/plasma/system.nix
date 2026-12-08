{ config, host, lib, pkgs, ... }:

let
  # nixpkgs deletes ksycoca every login and switch, forcing a rebuild on the
  # login path; only delete it when the system changed.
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
lib.mkIf host.isPlasma {
  system.userActivationScripts.rebuildSycoca = lib.mkForce rebuildSycocaIfChanged;
  systemd.user.services.nixos-rebuild-sycoca.script = lib.mkForce rebuildSycocaIfChanged;

  # Session services with nothing to do here, masked.
  systemd.user.services = {
    # No-op with an empty session (home/kwin.nix, stored as "emptySession");
    # masked only while every user has that.
    plasma-restoresession = lib.mkIf (lib.all
      (u: u.programs.plasma.session.sessionRestore.restoreOpenApplicationsOnLogin == "emptySession")
      (lib.attrValues config.home-manager.users)) { enable = false; };
    kunifiedpush-distributor.enable = false;   # for NeoChat/Tokodon/Itinerary, none installed
    plasma-gmenudbusmenuproxy.enable = false;  # no global menu
    plasma-kaccess.enable = false;             # only forwards X11 bells to KWin
    kde-baloo.enable = false;                  # indexing is off
    plasma-startupsound.enable = false;
    plasma-ksplash.enable = false;             # home/workspace.nix points its D-Bus name here
    plasma-krunner.enable = false;             # Look is the launcher; D-Bus-activated, so mask
    drkonqi-coredump-pickup.enable = false;    # core_pattern discards dumps (system-tuning)
    # plasma-core.target wants it directly, so the timer mask alone isn't enough.
    drkonqi-coredump-cleanup.enable = false;
  };
  systemd.user.sockets.drkonqi-coredump-launcher.enable = false;
  systemd.user.paths.drkonqi-sentry-postman.enable = false;
  systemd.user.timers = {
    drkonqi-sentry-postman.enable = false;
    drkonqi-coredump-cleanup.enable = false;
  };

  # Plain drop-ins: systemd.user.services would add NixOS's PATH and locale vars.
  systemd.user.units = {
    # libddcutil wakes every 100 ms, and DDC/CI can't work without hardware.i2c's
    # /dev/i2c-* access anyway.
    "plasma-powerdevil.service" = lib.mkIf (!config.hardware.i2c.enable) {
      overrideStrategy = "asDropin";
      text = ''
        [Service]
        Environment=POWERDEVIL_NO_DDCUTIL=1
      '';
    };

    # The FileManager1 daemon ("Show in folder") never exits: stop it 15 min after
    # start (fixed deadline; 124 = timeout's exit). Opened windows stay.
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
    # Pulled in by cupsd; KWin does ICC itself and colord-kde is X11-only.
    colord.enable = false;
    geoclue2.enable = false;

    desktopManager.plasma6.enable = true;
    # No Qt5 apps installed.
    desktopManager.plasma6.enableQt5Integration = false;
    displayManager.plasma-login-manager.enable = true;
  };

  programs.kde-pim.enable = false;

  environment = {
    plasma6.excludePackages = with pkgs.kdePackages; [
      kate
      qrca
      # Pulled in by fwupd; `fwupdmgr` still updates firmware.
      discover
      # Unused: remote desktop, music player, offline help, on-screen keyboard.
      krdp
      elisa
      khelpcenter
      plasma-keyboard
      qtvirtualkeyboard
      # Firefox has no native-messaging host for it; Firefox's own MPRIS stays.
      plasma-browser-integration
    ];
  };
}
