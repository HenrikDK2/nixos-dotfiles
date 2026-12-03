{ config, pkgs, lib, ... }:

{
  networking.hostName = "nixos";

  # One atomic `nft -f` at boot instead of ~50 iptables calls on the sysinit
  # path. Nothing here adds iptables rules of its own.
  networking.nftables.enable = true;

  # IPv4: the kernel already filters loosely. systemd's 50-default.conf sets
  # rp_filter=2 on each interface, and the kernel uses the higher of "all" and
  # the interface. The firewall's loose chain would repeat that with a route
  # lookup on every received packet. IPv6 has no kernel rp_filter, and
  # NetworkManager can turn IPv6 back on per connection despite
  # system-tuning's disable_ipv6. On a single uplink with a default route the
  # loose check accepts every source address anyway, so nothing is lost.
  networking.firewall.checkReversePath = false;

  # ModemManager only serves mobile-broadband modems, and it probes serial and
  # USB devices as they appear. NetworkManager turns it on by default.
  networking.modemmanager.enable = false;

  # Desktops: no boot-time start. NetworkManager starts wpa_supplicant over
  # D-Bus (the package's activation file points at this same unit) as soon as
  # a Wi-Fi card or USB dongle needs it, so without Wi-Fi it never runs.
  # Laptops keep the stock boot-time start.
  systemd.services.wpa_supplicant.wantedBy =
    lib.mkIf (config.dotfiles.hardware.formFactor != "laptop") (lib.mkForce [ ]);

  # D-Bus activated on the first event anyway; no need to start it at boot.
  systemd.services.NetworkManager-dispatcher.wantedBy = lib.mkForce [ ];

  # Its only work here is an empty static resolvconf record, because
  # networking.nameservers, search and domain are empty; it comes back by
  # itself if any of those get set. (Hand-written networking.localCommands
  # would need this line removed.)
  systemd.services.network-local-commands.enable = lib.mkIf
    (with config.networking; nameservers == [ ] && search == [ ] && domain == null)
    (lib.mkForce false);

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


    plugins = with pkgs; [
      networkmanager-openvpn
    ];
  };
}
