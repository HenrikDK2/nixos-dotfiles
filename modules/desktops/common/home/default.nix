{ pkgs, ... }:

{
  imports = [
    ./autostart.nix
    ./cursor.nix
  ];

  home.packages = with pkgs; [
    wl-clipboard
    p7zip
    # unrar is unfree, so cache.nixos.org never has it and it is compiled here
    # after every stdenv change. nixpkgs compiles the same sources twice, once
    # more for libunrar.so, which nothing here loads (Ark and the rest run the
    # unrar binary). Build only the binary: about half the CPU time, and
    # bin/unrar is byte-identical.
    (unrar.overrideAttrs {
      buildPhase = ''
        runHook preBuild
        make -C unrar -j$NIX_BUILD_CORES
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        install -Dm755 unrar/unrar -t $out/bin/
        install -Dm644 unrar/{acknow.txt,license.txt} -t $out/share/doc/unrar/
        install -Dm644 unrar/dll.hpp -t $dev/include/unrar/
        runHook postInstall
      '';
    })
  ];
}
