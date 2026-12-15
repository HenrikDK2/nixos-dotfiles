{ config, lib, ... }:

let
  shareAccounts = lib.filterAttrs (_: account: account.smb.enable) config.accounts;
  hosting = shareAccounts != { };
  sharePath = name: "${config.users.users.${name}.home}/Shared";
in
{
  services.samba = lib.mkIf hosting {
    enable = true;
    openFirewall = false;
    nmbd.enable = false;
    winbindd.enable = false;

    settings = {
      global = {
        security = "user";
        "server role" = "standalone server";
        "server min protocol" = "SMB2_02";
        "smb ports" = "445";
        "map to guest" = "Never";
        "usershare max shares" = 0;
        "restrict anonymous" = 2;
        "access based share enum" = true;
        "load printers" = false;
        "disable spoolss" = true;
        "printing" = "bsd";
        "printcap name" = "/dev/null";
      };
    };
  };

  systemd.tmpfiles.settings."10-samba-shares" = lib.mapAttrs'
    (name: _: lib.nameValuePair (sharePath name) {
      d = {
        user = name;
        group = config.users.users.${name}.group;
        mode = "0700";
      };
    })
    shareAccounts;

  # Discover shares on every connected network, including ZeroTier, even when
  # this machine has no shared folders of its own.
  services.samba-wsdd = {
    enable = true;
    discovery = true;
    openFirewall = false;
    extraOptions = [ "--shortlog" "--source-port=37020" ]
      ++ lib.optional (!hosting) "--no-host";
  };

  networking.firewall = {
    allowedTCPPorts = lib.optionals hosting [ 445 5357 ];
    # Fix the discovery reply port so multicast probes can receive unicast
    # replies through the stateful firewall.
    allowedUDPPorts = [ 3702 37020 ];
  };

  # GVfs uses this system socket. Its users need write permission to connect;
  # the upstream service otherwise keeps the socket private to its dynamic user.
  systemd.services.samba-wsdd.serviceConfig = {
    Group = "users";
    UMask = lib.mkForce "0007";
    Restart = "on-failure";
  };
  systemd.tmpfiles.rules = [
    "L /run/wsdd.socket - - - - /run/wsdd/wsdd.sock"
  ];

  services.avahi = {
    enable = lib.mkDefault true;
    openFirewall = true;
    nssmdns4 = true;
    settings.publish = {
      disable-publishing = false;
      publish-addresses = true;
    };
    extraServiceFiles = lib.optionalAttrs hosting {
      smb = ''
        <?xml version="1.0" standalone='no'?>
        <!DOCTYPE service-group SYSTEM "avahi-service.dtd">
        <service-group>
          <name replace-wildcards="yes">%h</name>
          <service>
            <type>_smb._tcp</type>
            <port>445</port>
          </service>
        </service-group>
      '';
    };
  };
}
