{ pkgs, lib, helpers, ... }:

{
  networking.hostName = "nixos";

  # One atomic `nft -f` at boot instead of ~50 iptables calls on the sysinit
  # path. Nothing here adds iptables rules of its own.
  networking.nftables.enable = true;

  # ModemManager only serves mobile-broadband modems, and it probes serial and
  # USB devices as they appear. NetworkManager turns it on by default.
  networking.modemmanager.enable = false;

  # Desktops: no boot-time start. NetworkManager starts wpa_supplicant over
  # D-Bus (the package's activation file points at this same unit) when it
  # manages a Wi-Fi device; with Wi-Fi unmanaged below it never runs.
  # Laptops keep the stock boot-time start.
  systemd.services.wpa_supplicant.wantedBy =
    lib.mkIf (!helpers.isLaptop) (lib.mkForce [ ]);

  # D-Bus activated on the first event anyway; no need to start it at boot.
  systemd.services.NetworkManager-dispatcher.wantedBy = lib.mkForce [ ];

  # Its only work here is an empty static resolvconf record, because
  # networking.nameservers, search and domain are empty. Re-enable it if any
  # of those get set.
  systemd.services.network-local-commands.enable = lib.mkForce false;

  # Cloudflare first, then the DHCP servers. openresolv does this itself
  # (NetworkManager writes through it), so no dispatcher script runs on every
  # link or DHCP event the way insertNameservers' 02overridedns does.
  networking.resolvconf.extraConfig = "name_servers='1.1.1.1 1.0.0.1'";

  networking.networkmanager = {
    enable = true;
    dns = "default";

    # 0 = retry autoconnect without limit. The default gives up after 4 tries
    # and waits 5 minutes (or a replug), which the old login script covered.
    settings.main."autoconnect-retries-default" = 0;

    # Desktops are on Ethernet: no Wi-Fi scans, and wpa_supplicant is never
    # D-Bus activated. Harmless without a Wi-Fi chip; drop this if a desktop
    # ever needs Wi-Fi (a card or USB dongle), or it gets no connection.
    unmanaged = lib.mkIf (!helpers.isLaptop) [ "type:wifi" ];

    plugins = with pkgs; [
      networkmanager-openvpn
    ];
  };
}
