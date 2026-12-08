# Discord without TTS (drops speech-dispatcher).
{ discord }:

discord.override { withTTS = false; }
