{ lib, osConfig, helpers, ... }:

# middleButtonEmulation: libinput holds back every left or right press for up
# to 50 ms to see whether the other button follows (a left+right chord would
# then be a middle click). These mice have a middle button, so it is pinned
# off rather than left to the default.
let
  mouse = d: {
    inherit (d) name;
    vendorId = d.vendor;
    productId = d.product;
    accelerationProfile = "none";
    middleButtonEmulation = false;
    enable = true;
  };

  # IDs from lib/peripherals.nix, shared with the udev and USB power rules.
  inherit (helpers.peripherals) logitechProX2;
in
lib.mkIf (osConfig.dotfiles.desktop == "plasma") {
  programs.plasma.input.mice = map mouse [
    logitechProX2.wireless
    logitechProX2.receiver
    logitechProX2.wired
  ];
}
