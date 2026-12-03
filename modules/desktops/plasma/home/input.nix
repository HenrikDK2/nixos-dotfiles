{ lib, osConfig, ... }:

# middleButtonEmulation: libinput holds back every left or right press for up
# to 50 ms to see whether the other button follows (a left+right chord would
# then be a middle click). These mice have a middle button, so it is pinned
# off rather than left to the default.
lib.mkIf (osConfig.dotfiles.desktop == "plasma") {
  programs.plasma.input.mice = [
    {
      # Wireless
      name = "Logitech PRO X 2";
      vendorId = "046d";
      productId = "40a9";
      accelerationProfile = "none";
      middleButtonEmulation = false;
      enable = true;
    }

    {
      # Wireless receiver
      name = "Logitech USB Receiver";
      vendorId = "046d";
      productId = "c54d";
      accelerationProfile = "none";
      middleButtonEmulation = false;
      enable = true;
    }

    {
      # Wired
      name = "Logitech PRO X 2";
      vendorId = "046d";
      productId = "c09b";
      accelerationProfile = "none";
      middleButtonEmulation = false;
      enable = true;
    }
  ];
}
