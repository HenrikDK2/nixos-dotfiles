{ ... }:

{
  nixpkgs.overlays = [
    (final: prev: { discord = prev.discord.override { withTTS = false; }; })
  ];
}
