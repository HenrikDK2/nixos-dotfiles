{ config, pkgs, host, lib, helpers, ... }:

let
  inherit (helpers.peripherals) wooting;

  # uaccess for Wootility and other config tools.
  wootingLegacyRules = k: ''
    # ${k.name} Legacy
    SUBSYSTEM=="hidraw", ATTRS{idVendor}=="${k.vendor}", ATTRS{idProduct}=="${k.product}", TAG+="uaccess"
    SUBSYSTEM=="usb", ATTRS{idVendor}=="${k.vendor}", ATTRS{idProduct}=="${k.product}", TAG+="uaccess"

    # ${k.name} update mode
    SUBSYSTEM=="hidraw", ATTRS{idVendor}=="${k.vendor}", ATTRS{idProduct}=="${k.updateProduct}", TAG+="uaccess"
  '';
in
{
  environment.systemPackages = with pkgs; [
    usbutils
    hdparm
  ];

  services.udev.extraRules = lib.concatStringsSep "\n" (
    # SATA/HDD power: desktops only; laptops keep power saving.
    lib.optional (!host.isLaptop) ''
      # SATA Active Link Power Management
      ACTION=="add", SUBSYSTEM=="scsi_host", KERNEL=="host*", ATTR{link_power_management_policy}=="*", ATTR{link_power_management_policy}="max_performance"

      # Prevent HDD standby and head parking. Once when the disk appears:
      # change events (e.g. partition rescans) don't need another hdparm fork.
      ACTION=="add", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", ATTRS{id/bus}=="ata", RUN+="${pkgs.hdparm}/bin/hdparm -B 254 -S 0 /dev/%k"
    ''
  ++ [
    # I/O schedulers. Skip the write if already set: each write freezes the
    # queue for 15-30 ms, and change events fire on every writable close.
    ''
      # HDD -> BFQ
      ACTION=="add|change", KERNEL=="sd[a-z]*", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}!="*[[]bfq[]]*", ATTR{queue/scheduler}="bfq"

      # SATA/SCSI SSD and MMC -> mq-deadline
      ACTION=="add|change", KERNEL=="sd[a-z]*|mmcblk[0-9]*", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}!="*[[]mq-deadline[]]*", ATTR{queue/scheduler}="mq-deadline"

      # NVMe -> none
      ACTION=="add|change", KERNEL=="nvme[0-9]*", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}!="*[[]none[]]*", ATTR{queue/scheduler}="none"
    ''
  ]

  # Wooting keyboards
  ++ map wootingLegacyRules wooting.legacy
  ++ [
    ''
      # Generic Wooting devices
      SUBSYSTEM=="hidraw", ATTRS{idVendor}=="${wooting.vendor}", TAG+="uaccess"
      SUBSYSTEM=="usb", ATTRS{idVendor}=="${wooting.vendor}", TAG+="uaccess"
    ''
  ]);
}
