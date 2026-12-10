# USB IDs of the input devices this config sets up by name: udev access and
# power rules (modules/hardware/udev.nix, modules/performance/latency.nix) and Plasma's
# per-mouse settings. Plain data; lives outside modules/ so importModules
# doesn't take it for a module. IDs are as `lsusb` prints them.
{
  wooting = {
    # Current firmware: every model, in normal and update mode, under
    # Wooting's own vendor ID.
    vendor = "31e3";

    # Older firmware on the Wooting One and Two used Atmel's vendor ID, with
    # one product ID in normal mode and another while updating.
    legacy = [
      { name = "Wooting One"; vendor = "03eb"; product = "ff01"; updateProduct = "2402"; }
      { name = "Wooting Two"; vendor = "03eb"; product = "ff02"; updateProduct = "2403"; }
    ];
  };

  logitechProX2 = {
    # The mouse itself through the receiver: the device KWin sees.
    wireless = { name = "Logitech PRO X 2"; vendor = "046d"; product = "40a9"; };
    # The LIGHTSPEED receiver: the USB device itself.
    receiver = { name = "Logitech USB Receiver"; vendor = "046d"; product = "c54d"; };
    # Plugged in by cable.
    wired = { name = "Logitech PRO X 2"; vendor = "046d"; product = "c09b"; };
  };
}
