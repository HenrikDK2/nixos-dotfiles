# Discord without text-to-speech, which pulls in speech-dispatcher. Only the
# wrapper changes, and Discord is unfree, so it's assembled locally from the
# binary tarball anyway.
{ discord }:

discord.override { withTTS = false; }
