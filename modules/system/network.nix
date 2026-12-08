{ config, pkgs, host, lib, ... }:

{
  networking.hostName = "nixos";

  # One atomic `nft -f` at boot instead of ~50 iptables calls.
  networking.nftables.enable = true;

  # Kernel rp_filter=2 (systemd default) already covers IPv4; on one uplink the
  # loose check accepts everything anyway, so skip its per-packet route lookup.
  networking.firewall.checkReversePath = false;

  # Mobile broadband only; probes every serial/USB device.
  networking.modemmanager.enable = false;

  # Desktops: NetworkManager D-Bus-activates it when Wi-Fi is present.
  systemd.services.wpa_supplicant.wantedBy =
    lib.mkIf (!host.isLaptop) (lib.mkForce [ ]);

  # D-Bus activated on first event.
  systemd.services.NetworkManager-dispatcher.wantedBy = lib.mkForce [ ];

  # Only writes an empty resolvconf record. Remove if using networking.localCommands.
  systemd.services.network-local-commands.enable = lib.mkIf
    (with config.networking; nameservers == [ ] && search == [ ] && domain == null)
    (lib.mkForce false);

  # Cloudflare before DHCP DNS, via openresolv (no dispatcher script per event).
  networking.resolvconf.extraConfig = "name_servers='1.1.1.1 1.0.0.1'";

  networking.networkmanager = {
    enable = true;
    dns = "default";

    # Retry forever; the default gives up after 4 tries for 5 minutes.
    settings.main."autoconnect-retries-default" = 0;


    plugins = with pkgs; [
      networkmanager-openvpn
    ];
  };
}
