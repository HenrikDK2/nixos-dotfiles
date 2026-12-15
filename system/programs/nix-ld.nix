{ pkgs, lib, ... }:

let
  desktopLibraries = with pkgs; [
    # Wayland and X11/Xwayland
    wayland
    libxkbcommon
    libx11
    libxcb
    libxcursor
    libxi

    # OpenGL/EGL and Vulkan loaders
    libglvnd
    vulkan-loader

    # Fonts and audio
    fontconfig
    freetype
    alsa-lib
  ];
in
{
  programs.nix-ld = {
    enable = true;
    # Keep the module's default runtimes for foreign Linux executables.
    libraries = desktopLibraries;
  };

  # Also support native Nix-linked applications that dlopen desktop libraries.
  # Use the system-selected Mesa drivers rather than adding a second Mesa build.
  # Session-wide compatibility intentionally trades some library isolation.
  environment.sessionVariables.LD_LIBRARY_PATH =
    lib.makeLibraryPath desktopLibraries + ":/run/opengl-driver/lib";
}
