{ config, pkgs, lib, ... }:

{
  networking.hostName = config.host.name;

  networking.nftables.enable = true;

  networking.firewall.checkReversePath = false;

  networking.modemmanager.enable = false;

  systemd.services.wpa_supplicant.wantedBy = lib.mkForce [ ];

  systemd.services.NetworkManager-dispatcher.wantedBy = lib.mkForce [ ];

  systemd.services.network-local-commands.enable = lib.mkForce false;

  networking.resolvconf.extraConfig = ''
    name_servers='1.1.1.1 1.0.0.1'
  '' + lib.optionalString (config.services.nscd.enable && config.services.nscd.enableNsncd) ''
    # NixOS restarts nscd on every resolv.conf update to drop its cache.
    # nsncd has no cache, and the restarts at boot (one per interface and DNS
    # change) hit the start limit and leave it failed, breaking NSS lookups.
    libc_restart=
  '';

  # Nothing here needs the network up before boot completes (Samba and
  # ZeroTier cope with it coming up later); this held up boot by ~17 s.
  systemd.services.NetworkManager-wait-online.enable = false;

  networking.networkmanager = {
    enable = true;
    dns = "default";

    settings.main."autoconnect-retries-default" = 0;

    plugins = with pkgs; [
      networkmanager-openvpn
    ];
  };
}
