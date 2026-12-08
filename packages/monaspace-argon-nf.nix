# Monaspace Argon NF's 4 styles, not the 670 MB superfamily. Stilra's terminal
# font, and fastfetch icon fallback (Symbols Nerd Font draws them ~1.4x too big).
{ runCommandLocal, monaspace }:

runCommandLocal "monaspace-argon-nf" { } ''
  install -Dm444 -t $out/share/fonts/opentype \
    ${monaspace.nerdfonts}/share/fonts/opentype/MonaspaceArgonNF-{Regular,Bold,Italic,BoldItalic}.otf
''
