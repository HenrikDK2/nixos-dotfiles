{ config, pkgs, lib, ... }:

{
  networking.hostName = config.host.name;

  networking.nftables.enable = true;

  networking.firewall.checkReversePath = false;

  networking.modemmanager.enable = false;

  systemd.services.wpa_supplicant.wantedBy = lib.mkForce [ ];

  systemd.services.NetworkManager-dispatcher.wantedBy = lib.mkForce [ ];

  systemd.services.network-local-commands.enable = lib.mkForce false;

  networking.resolvconf.extraConfig = "name_servers='1.1.1.1 1.0.0.1'";

  networking.networkmanager = {
    enable = true;
    dns = "default";

    settings.main."autoconnect-retries-default" = 0;

    plugins = with pkgs; [
      networkmanager-openvpn
    ];
  };
}
