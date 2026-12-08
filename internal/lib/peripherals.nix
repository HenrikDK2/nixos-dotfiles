# USB IDs (as lsusb prints them) for udev rules and Plasma mouse settings.
{
  wooting = {
    # Current firmware, all models and modes.
    vendor = "31e3";

    # Old One/Two firmware: Atmel vendor ID, separate update-mode product.
    legacy = [
      { name = "Wooting One"; vendor = "03eb"; product = "ff01"; updateProduct = "2402"; }
      { name = "Wooting Two"; vendor = "03eb"; product = "ff02"; updateProduct = "2403"; }
    ];
  };

  logitechProX2 = {
    # Mouse via receiver; the device KWin sees.
    wireless = { name = "Logitech PRO X 2"; vendor = "046d"; product = "40a9"; };
    # LIGHTSPEED receiver.
    receiver = { name = "Logitech USB Receiver"; vendor = "046d"; product = "c54d"; };
    wired = { name = "Logitech PRO X 2"; vendor = "046d"; product = "c09b"; };
  };
}
