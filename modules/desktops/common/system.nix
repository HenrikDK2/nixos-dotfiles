# What every desktop gets, whichever one settings.nix picks.
{ config, host, lib, pkgs, ... }:

{
  # The repo relies on these on any desktop (GameBoost needs power-profiles-daemon).
  # Bluetooth sits one step above COSMIC's mkDefault; a second mkDefault conflicts.
  services.power-profiles-daemon.enable = true;
  services.fwupd.enable = true;
  services.upower.enable = config.powerManagement.enable;
  programs.dconf.enable = true;
  systemd.defaultUnit = "graphical.target";
  hardware.bluetooth.enable = lib.mkOverride 900 false;

  # Only serves Flatpak/Snap apps, and there are none. xdg-desktop-portal then
  # logs "fuse mount point unknown" once; harmless.
  systemd.user.services.xdg-document-portal.enable = false;

  # core_pattern discards every dump (system-tuning), so its socket would sit idle.
  systemd.coredump.enable = false;

  services = {
    xserver.enable = true;

    printing.enable = true;
    # Socket-activated cupsd only exits when idle with the web UI off.
    printing.webInterface = false;

    # Unused; off, websites can't start speech-dispatcher through Firefox either.
    orca.enable = false;
    speechd.enable = false;

    # HID peripherals report battery by uevent; nothing to poll on a desktop.
    upower.noPollBatteries =
      lib.mkIf (!host.isLaptop) true;
  };

  # Defaults add unifont, Noto CJK serif, FreeFont and TeX Gyre, and every GUI
  # process sorts the whole set for fallback.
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

  # The NixOS manual's option docs slow every evaluation; man pages stay.
  documentation.nixos.enable = false;
  documentation.info.enable = false;

  # fish's man index would be rebuilt every boot (rsync --checksum + mandb);
  # build it with the system instead.
  documentation.man.cache.generateAtRuntime = false;

  # D-Bus-activated on first use instead of at boot; nothing needs it at login.
  systemd.services.accounts-daemon.wantedBy = lib.mkForce [ ];

  environment.sessionVariables.SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
}
