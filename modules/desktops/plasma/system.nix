{ config, lib, pkgs, ... }:

let
  # nixpkgs deletes KDE's service cache (ksycoca) at every login (twice) and
  # every switch, because KDE can't see changes inside /nix/store; the first
  # KDE process then rebuilds it from scratch on the login path. Only delete
  # it when the system (which includes Home Manager) actually changed. Apps
  # in ~/.local/share/applications are still picked up by KDE itself.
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
lib.mkIf (config.dotfiles.desktop == "plasma") {
  system.userActivationScripts.rebuildSycoca = lib.mkForce rebuildSycocaIfChanged;
  systemd.user.services.nixos-rebuild-sycoca.script = lib.mkForce rebuildSycocaIfChanged;

  # Session services with nothing to do here, masked:
  # - KDE's UnifiedPush distributor: push for NeoChat/Tokodon/Itinerary,
  #   none of which are installed; it only idles all session.
  # - The GTK global-menu proxy: there is no global menu in the panel or
  #   title bar to feed.
  # - kaccess: only forwards X11 bell events to KWin, so old X11/XWayland
  #   apps ringing the terminal bell are now silent.
  # - Baloo (indexing is off, it only ran its ExecCondition) and the login
  #   sound.
  # - The login splash: a QML process animating while the autostart apps load.
  #   home/workspace.nix points its D-Bus name at this masked unit.
  # - DrKonqi: core_pattern sends every dump to /dev/null (system-tuning), so
  #   its journal scan, cleanup and Sentry path watch never find anything.
  # - KRunner: Look (Meta+Space) is the launcher and KRunner's own shortcut
  #   is unbound. It ships in plasma-workspace (not kdePackages.krunner, which
  #   is only the runner library Kickoff loads in-process) and is D-Bus
  #   activated, so masking the unit is what keeps it from starting.
  systemd.user.services = {
    # Session restore: a qdbus call to ksmserver at every login, which returns
    # at once when the session starts empty (startWithEmptySession in
    # home/kwin.nix; plasma-manager stores it as "emptySession"). Masked only
    # while every user has that, so picking a restore mode there unmasks it.
    plasma-restoresession = lib.mkIf (lib.all
      (u: u.programs.plasma.session.sessionRestore.restoreOpenApplicationsOnLogin == "emptySession")
      (lib.attrValues config.home-manager.users)) { enable = false; };
    kunifiedpush-distributor.enable = false;
    plasma-gmenudbusmenuproxy.enable = false;
    plasma-kaccess.enable = false;
    kde-baloo.enable = false;
    plasma-startupsound.enable = false;
    plasma-ksplash.enable = false;
    plasma-krunner.enable = false;
    drkonqi-coredump-pickup.enable = false;
    # plasma-core.target wants it directly, so the timer mask alone isn't enough.
    drkonqi-coredump-cleanup.enable = false;
  };
  systemd.user.sockets.drkonqi-coredump-launcher.enable = false;
  systemd.user.paths.drkonqi-sentry-postman.enable = false;
  systemd.user.timers = {
    drkonqi-sentry-postman.enable = false;
    drkonqi-coredump-cleanup.enable = false;
  };

  # Plain drop-ins on Plasma's own units (systemd.user.services would also add
  # NixOS's default PATH and locale variables to them).
  systemd.user.units = {
    # libddcutil's display-recheck thread wakes every 100 ms all session.
    # DDC/CI (monitor brightness over the cable) needs read/write access to
    # /dev/i2c-*, which only hardware.i2c grants here, so it can't work anyway.
    "plasma-powerdevil.service" = lib.mkIf (!config.hardware.i2c.enable) {
      overrideStrategy = "asDropin";
      text = ''
        [Service]
        Environment=POWERDEVIL_NO_DDCUTIL=1
      '';
    };

    # Dolphin's FileManager1 daemon is started over D-Bus by "Show in folder"
    # and never exits. The folder windows it opens run as their own app units
    # and stay open. Stop it 15 minutes after it started (a fixed deadline, not
    # an idle timer; 124 is timeout's exit code); the next call starts it
    # again. A Properties dialog requested over FileManager1
    # (ShowItemProperties) runs inside the daemon and closes at that mark;
    # nothing here uses that call, as apps open Properties themselves.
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
    # cupsd turns colord on; KWin does display ICC itself, and colord-kde's
    # kded module is X11-only.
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
      # Installed only because fwupd is on; firmware updates still work with
      # `fwupdmgr`.
      discover
      # Unused here: remote desktop server, music player, offline help and the
      # on-screen keyboard (no touchscreen).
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
