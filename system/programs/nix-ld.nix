{ pkgs, ... }:

{
  programs.nix-ld = {
    enable = true;

    # Runtime libraries for native Linux downloads such as NVForever (Bevy/winit).
    # Common runtimes, including libudev, come from the NixOS module's defaults.
    libraries = with pkgs; [
      alsa-lib
      libxkbcommon
      wayland
      vulkan-loader

      # Winit's X11/Xwayland backend loads these libraries at runtime.
      libx11
      libxcb
      libxcursor
      libxi
    ];
  };
}
