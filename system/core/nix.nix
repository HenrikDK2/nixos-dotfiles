{ lib, ... }:

{
  nixpkgs.config.allowUnfree = true;

  environment.variables.NIX_REMOTE = "daemon";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
  };

  services.userdbd.silenceHighSystemUsers = true;

  systemd.services.logrotate.startAt = lib.mkForce "daily";
  systemd.timers.logrotate.timerConfig = {
    Persistent = true;
    RandomizedDelaySec = "1h";
  };
  systemd.services.logrotate-checkconf.enable = false;

  services.journald.settings.Journal = {
    SystemMaxUse = "256M";
    SystemMaxFileSize = "32M";
    MaxRetentionSec = "1month";
  };

  system.stateVersion = "26.11";
}
