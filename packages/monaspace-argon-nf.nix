# The four standard styles of Monaspace Argon NF, without the rest of the
# 670 MB Nerd Font superfamily. fastfetch's Kernel, Packages and CPU icons
# are Nerd Font glyphs that fontconfig takes from this font by fallback
# (Symbols Nerd Font draws them about 1.4x larger, not fitted to the
# terminal cell), and the Stilra terminal uses it directly.
{ runCommandLocal, monaspace }:

runCommandLocal "monaspace-argon-nf" { } ''
  install -Dm444 -t $out/share/fonts/opentype \
    ${monaspace.nerdfonts}/share/fonts/opentype/MonaspaceArgonNF-{Regular,Bold,Italic,BoldItalic}.otf
''
