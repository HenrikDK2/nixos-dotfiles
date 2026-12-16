{ config, lib, pkgs, ... }:

{
  services.power-profiles-daemon.enable = true;
  services.fwupd.enable = true;
  services.upower.enable = config.powerManagement.enable;
  programs.dconf.enable = true;
  systemd.defaultUnit = "graphical.target";
  hardware.bluetooth.enable = lib.mkOverride 900 config.host.bluetooth;

  systemd.user.services.xdg-document-portal.enable = false;

  systemd.coredump.enable = false;

  services = {
    xserver.enable = true;

    printing.enable = true;
    printing.webInterface = false;

    orca.enable = false;
    speechd.enable = false;

    upower.noPollBatteries = true;
  };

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

  documentation.nixos.enable = false;
  documentation.info.enable = false;

  documentation.man.cache.generateAtRuntime = false;

  systemd.services.accounts-daemon.wantedBy = lib.mkForce [ ];

  environment.sessionVariables.SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
}
