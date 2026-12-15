{ pkgs, lib, ... }:

let
  runtimeLibraries = with pkgs; [
    # Audio
    alsa-lib

    # Wayland
    wayland
    libxkbcommon

    # OpenGL / Vulkan
    libglvnd
    vulkan-loader

    # Fonts
    fontconfig
    freetype

    # X11 / Xwayland
    libx11
    libxcb
    libxcursor
    libxi
  ];
in
{
  programs.nix-ld = {
    enable = true;
    libraries = runtimeLibraries;
  };

  environment.sessionVariables.LD_LIBRARY_PATH =
    lib.makeLibraryPath runtimeLibraries
    + ":/run/opengl-driver/lib";
}
