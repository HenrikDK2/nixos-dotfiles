{ pkgs, ... }:

let
  runtimeLibraries = with pkgs; [
    # Core runtime
    stdenv.cc.cc.lib
    glib
    zlib
    zstd
    openssl
    curl
    expat
    libxml2
    libunwind
    libusb1
    systemd

    # Audio
    alsa-lib
    pipewire
    libpulseaudio

    # Wayland
    wayland
    libxkbcommon

    # OpenGL / Vulkan
    libglvnd
    vulkan-loader
    libdrm
    libdisplay-info

    # Fonts
    fontconfig
    freetype

    # X11 / Xwayland
    libx11
    libxcb
    libxcursor
    libxi
    libxext
    libxrandr
    libxrender
    libxfixes
    libxcomposite
    libxdamage
    libxshmfence
    libxscrnsaver

    # Desktop applications
    gtk3
    gtk4
    dbus
    nss
    nspr
  ];
in
{
  # Foreign Linux binaries
  programs.nix-ld = {
    enable = true;
    libraries = runtimeLibraries;
  };

  # Native AppImage execution
  programs.appimage = {
    enable = true;
    binfmt = true;
  };

  # Common development and compilation tools
  environment.systemPackages = with pkgs; [
    gcc
    gnumake
    cmake
    meson
    ninja
    pkg-config
    glslang
    spirv-tools
    flex
    bison
    git
    python3
    binutils
    wayland-scanner
    wayland-protocols

    # FHS compatibility fallback
    steam-run
  ];
}
