{ config, lib, pkgs, helpers, ... }:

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
{
  system.userActivationScripts.rebuildSycoca = lib.mkForce rebuildSycocaIfChanged;
  systemd.user.services.nixos-rebuild-sycoca.script = lib.mkForce rebuildSycocaIfChanged;

  # Session services with nothing to do here, masked:
  # - KDE's UnifiedPush distributor: push for NeoChat/Tokodon/Itinerary,
  #   none of which are installed; it only idles all session.
  # - The GTK global-menu proxy: there is no global menu in the panel or
  #   title bar to feed.
  # - kaccess: only forwards X11 bell events to KWin, so old X11/XWayland
  #   apps ringing the terminal bell are now silent.
  # - The document portal: exposes host files to Flatpak/Snap apps, and none
  #   are installed. xdg-desktop-portal logs "Document portal fuse mount point
  #   unknown" once at start and carries on; xdg-permission-store stays.
  # - Baloo (indexing is off, it only ran its ExecCondition) and the login
  #   sound.
  # - The login splash: a QML process animating while the autostart apps load.
  # - DrKonqi: core_pattern sends every dump to /dev/null (system-tuning), so
  #   its journal scan, cleanup and Sentry path watch never find anything.
  systemd.user.services = {
    kunifiedpush-distributor.enable = false;
    plasma-gmenudbusmenuproxy.enable = false;
    plasma-kaccess.enable = false;
    xdg-document-portal.enable = false;
    kde-baloo.enable = false;
    plasma-startupsound.enable = false;
    plasma-ksplash.enable = false;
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

  # No dump is ever written (see above), so its socket only sits armed.
  systemd.coredump.enable = false;

  # lactd is in systemd.packages, so this becomes a drop-in by itself.
  systemd.services.lactd.environment.MALLOC_ARENA_MAX = "2";

  # Discord's TTS pulls in speech-dispatcher. Only the wrapper changes, and
  # Discord is unfree, so it's assembled locally from the binary tarball
  # anyway. Home Manager uses the global pkgs, so it gets this one too.
  nixpkgs.overlays = [
    (final: prev: { discord = prev.discord.override { withTTS = false; }; })
  ];

  services = {
    xserver = {
      enable = true;
      xkb.layout = "dk";
    };

    printing.enable = true;
    # Under systemd, socket-activated cupsd only exits when idle with the web
    # interface (localhost:631) off.
    printing.webInterface = false;
    # cupsd turns colord on; KWin does display ICC itself, and colord-kde's
    # kded module is X11-only.
    colord.enable = false;
    lact.enable = true;
    geoclue2.enable = false;

    # Screen reader and text-to-speech, on by default with Plasma. Not used
    # here; off, websites can't start speech-dispatcher through Firefox either.
    orca.enable = false;
    speechd.enable = false;

    # HID peripherals report their battery by uevent; nothing to poll on a
    # desktop.
    upower.noPollBatteries = lib.mkIf (!helpers.isLaptop) true;

    desktopManager.plasma6.enable = true;
    # No Qt5 apps installed.
    desktopManager.plasma6.enableQt5Integration = false;
    displayManager.plasma-login-manager.enable = true;
  };

  # The defaults add unifont, Noto CJK serif, FreeFont and TeX Gyre on top of
  # Plasma's Noto, and every GUI process sorts the whole set for fallback.
  fonts.enableDefaultPackages = false;
  fonts.packages = with pkgs; [
    dejavu_fonts
    liberation_ttf
    noto-fonts-cjk-sans
    noto-fonts-color-emoji
  ];

  programs.appimage = {
    enable = true;
    binfmt = true;

    package = pkgs.appimage-run.override {
      extraPkgs = pkgs: [
        pkgs.libgpg-error
        pkgs.nghttp2
      ];
    };
  };

  programs.kde-pim.enable = false;

  # Offline NixOS manual (nixos-help, man configuration.nix) and info pages.
  # Building the manual's option docs makes every evaluation slower; ordinary
  # man pages and /share/doc stay.
  documentation.nixos.enable = false;
  documentation.info.enable = false;

  # fish turns on the man-page index (for `man <Tab>` completions) and has it
  # rebuilt at every boot: an rsync --checksum of every man page plus mandb.
  # Build it with the system instead (during auto-upgrade, in the background
  # slice); man, apropos and fish completions work the same.
  documentation.man.cache.generateAtRuntime = false;

  # Started over D-Bus on first use (System Settings > Users, the account
  # portal) instead of at every boot; no session component needs it at login.
  systemd.services.accounts-daemon.wantedBy = lib.mkForce [ ];

  environment = {
    sessionVariables.SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
    plasma6.excludePackages = with pkgs.kdePackages; [
      kate
      qrca
      krunner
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
