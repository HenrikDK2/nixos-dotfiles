# What every desktop gets, whichever one settings.nix picks.
{ config, lib, pkgs, ... }:

{
  # Plasma used to switch these on itself; the rest of the repo relies on
  # them with any desktop. GameBoost's hold switches power profiles through
  # power-profiles-daemon, and the fwupd tuning and maintenance expect fwupd.
  # COSMIC turns Bluetooth on with mkDefault, so it is pinned to today's
  # value one step above that (a second mkDefault would conflict).
  services.power-profiles-daemon.enable = true;
  services.fwupd.enable = true;
  services.upower.enable = config.powerManagement.enable;
  programs.dconf.enable = true;
  systemd.defaultUnit = "graphical.target";
  hardware.bluetooth.enable = lib.mkOverride 900 false;

  # The document portal exposes host files to Flatpak/Snap apps, and none are
  # installed. xdg-desktop-portal logs "Document portal fuse mount point
  # unknown" once at start and carries on; xdg-permission-store stays.
  systemd.user.services.xdg-document-portal.enable = false;

  # No dump is ever written (core_pattern sends every dump to /dev/null, see
  # system-tuning), so its socket only sits armed.
  systemd.coredump.enable = false;

  services = {
    xserver.enable = true;

    printing.enable = true;
    # Under systemd, socket-activated cupsd only exits when idle with the web
    # interface (localhost:631) off.
    printing.webInterface = false;

    # Screen reader and text-to-speech, on by default with Plasma. Not used
    # here; off, websites can't start speech-dispatcher through Firefox either.
    orca.enable = false;
    speechd.enable = false;

    # HID peripherals report their battery by uevent; nothing to poll on a
    # desktop.
    upower.noPollBatteries =
      lib.mkIf (config.dotfiles.hardware.formFactor != "laptop") true;
  };

  # The defaults add unifont, Noto CJK serif, FreeFont and TeX Gyre on top of
  # the desktop's Noto, and every GUI process sorts the whole set for fallback.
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

  environment.sessionVariables.SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
}
