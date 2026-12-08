# Binary only, skipping unused libunrar.so: unfree, so built locally, and this
# halves the build time.
{ unrar }:

unrar.overrideAttrs {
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
}
