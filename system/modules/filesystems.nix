{ lib, ... }:

{
  # noatime on every disk filesystem, wherever it is declared
  # (hardware-configuration.nix included): reading a file no longer writes its
  # access time back to disk. Nothing here reads atimes. A rootflags= kernel
  # parameter can't do this: the systemd initrd mounts / from fstab and only
  # uses rootflags together with a root= device. vfat (/boot) is left as it is.
  options.fileSystems = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule ({ config, ... }: {
      # config.options: a bare `options` here would declare options.
      config.options = lib.mkIf
        (lib.elem config.fsType [ "ext4" "btrfs" "xfs" "f2fs" ])
        [ "noatime" ];
    }));
  };
}
