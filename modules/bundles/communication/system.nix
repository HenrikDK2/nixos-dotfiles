{ config, lib, ... }:

{
  # Discord's TTS pulls in speech-dispatcher. Only the wrapper changes, and
  # Discord is unfree, so it's assembled locally from the binary tarball
  # anyway. Home Manager uses the global pkgs, so it gets this one too.
  config = lib.mkIf config.dotfiles.features.communication.enable {
    nixpkgs.overlays = [
      (final: prev: { discord = prev.discord.override { withTTS = false; }; })
    ];
  };
}
