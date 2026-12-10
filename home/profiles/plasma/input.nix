{ ... }:

let
  mouse = d: {
    inherit (d) name;
    vendorId = d.vendor;
    productId = d.product;
    accelerationProfile = "none";
    middleButtonEmulation = false;
    enable = true;
  };

  logitechProX2 = {
    wireless = { name = "Logitech PRO X 2"; vendor = "046d"; product = "40a9"; };
    receiver = { name = "Logitech USB Receiver"; vendor = "046d"; product = "c54d"; };
    wired = { name = "Logitech PRO X 2"; vendor = "046d"; product = "c09b"; };
  };
in
{
  programs.plasma.input.mice = map mouse [
    logitechProX2.wireless
    logitechProX2.receiver
    logitechProX2.wired
  ];
}
