{ pkgs, ... }:

{
  xdg.autostart.enable = true;
  xdg.configFile."autostart/xdg-user-dirs.desktop".text =
    "[Desktop Entry]\nType=Application\nName=User folders update\nHidden=true\n";

  home.packages = with pkgs; [
    wl-clipboard
    p7zip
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
