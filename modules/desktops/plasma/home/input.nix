{ host, lib, helpers, ... }:

# Middle-button emulation delays each left/right press up to 50 ms; these mice
# have a real middle button.
let
  mouse = d: {
    inherit (d) name;
    vendorId = d.vendor;
    productId = d.product;
    accelerationProfile = "none";
    middleButtonEmulation = false;
    enable = true;
  };

  # Shared with the udev and USB power rules (internal/lib/peripherals.nix).
  inherit (helpers.peripherals) logitechProX2;
in
lib.mkIf host.isPlasma {
  programs.plasma.input.mice = map mouse [
    logitechProX2.wireless
    logitechProX2.receiver
    logitechProX2.wired
  ];
}
