{ config, pkgs, lib, helpers, ... }:

let
  inherit (helpers.peripherals) wooting;

  # Logged-in users get access to the keyboards (uaccess), for Wootility and
  # other configuration tools. Legacy firmware: the raw HID node and the USB
  # device in normal mode, the HID node in update mode.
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
    # 1. SATA / HDD POWER MANAGEMENT
    # Desktops only: laptops keep the kernel and drive defaults (link power
    # saving, HDD spin-down) for battery life.
    lib.optional (config.dotfiles.hardware.formFactor != "laptop") ''
      # SATA Active Link Power Management
      ACTION=="add", SUBSYSTEM=="scsi_host", KERNEL=="host*", ATTR{link_power_management_policy}=="*", ATTR{link_power_management_policy}="max_performance"

      # Prevent HDD standby and head parking. Once when the disk appears:
      # change events (e.g. partition rescans) don't need another hdparm fork.
      ACTION=="add", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", ATTRS{id/bus}=="ata", RUN+="${pkgs.hdparm}/bin/hdparm -B 254 -S 0 /dev/%k"
    ''
  ++ [
    # 2. STORAGE SCHEDULERS
    # Each write is skipped when the disk already has that scheduler (the
    # bracketed entry). The kernel freezes the queue on every write, even an
    # unchanged one, stalling I/O to that disk for 15-30 ms, and writing
    # "none" also runs modprobe for "none-iosched". Change events follow
    # every close of a writable open (60-block.rules "watch"), so this is
    # not only at boot. With BFQ a module (nixpkgs common-config), the
    # kernel already defaults NVMe to none and single-queue disks to
    # mq-deadline; on any other default the write still happens.
    ''
      # HDD -> BFQ
      ACTION=="add|change", KERNEL=="sd[a-z]*", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}!="*[[]bfq[]]*", ATTR{queue/scheduler}="bfq"

      # SATA/SCSI SSD and MMC -> mq-deadline
      ACTION=="add|change", KERNEL=="sd[a-z]*|mmcblk[0-9]*", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}!="*[[]mq-deadline[]]*", ATTR{queue/scheduler}="mq-deadline"

      # NVMe -> none
      ACTION=="add|change", KERNEL=="nvme[0-9]*", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}!="*[[]none[]]*", ATTR{queue/scheduler}="none"
    ''
  ]

  # 3. WOOTING KEYBOARDS
  ++ map wootingLegacyRules wooting.legacy
  ++ [
    ''
      # Generic Wooting devices
      SUBSYSTEM=="hidraw", ATTRS{idVendor}=="${wooting.vendor}", TAG+="uaccess"
      SUBSYSTEM=="usb", ATTRS{idVendor}=="${wooting.vendor}", TAG+="uaccess"
    ''
  ]);
}
