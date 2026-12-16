{ pkgs, ... }:

let
  runtimeLibraries = with pkgs; [
    # Core runtime
    stdenv.cc.cc.lib
    glib
    zlib
    zstd
    elfutils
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
    libxcb-keysyms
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

  # Binaries built outside Nix against the Nix glibc ignore nix-ld, and their
  # dlopen() calls only find libraries through LD_LIBRARY_PATH. That variable
  # overrides every app's own RUNPATH (it broke Firefox's bundled NSS), so
  # nix-ld-run sets it per launch, only for such a binary (see the source).
  nix-ld-run = pkgs.runCommandCC "nix-ld-run" { buildInputs = [ pkgs.glibc.static ]; } ''
    mkdir -p $out/bin
    $CC -O2 -static -s -o $out/bin/nix-ld-run ${./files/nix-ld-run.c}
  '';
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

  cache.packages.nix-ld-run = { package = nix-ld-run; own = true; };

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

    nix-ld-run

    # Found by apps that scan $XDG_DATA_DIRS/fonts
    dejavu_fonts
  ];

  environment.pathsToLink = [ "/share/fonts" ];
}
