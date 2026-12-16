# An example of another machine: a laptop with Intel graphics. Only evaluated
# (nix eval .#nixosConfigurations.example-laptop.config.system.build.toplevel.drvPath)
# to keep the shared modules free of desktop-only assumptions.
{ importAll, lib, modulesPath, ... }:

{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ] ++ importAll ../system;

  host = {
    name = "example-laptop";
    primaryUser = "user";
    gpus = [ "intel" ];
    formFactor = "laptop";
    displayScale = 1.25;
  };

  accounts.user = {
    profile = "stilra";
    groups = [ "networkmanager" "wheel" ];
  };

  boot.initrd.availableKernelModules = [ "xhci_pci" "thunderbolt" "nvme" "usb_storage" "sd_mod" ];
  boot.kernelModules = [ "kvm-intel" ];

  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };

  fileSystems."/boot" = {
    device = "/dev/disk/by-label/boot";
    fsType = "vfat";
    options = [ "fmask=0077" "dmask=0077" ];
  };

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  hardware.cpu.intel.updateMicrocode = true;
}
