{ host, lib, ... }:

lib.mkIf host.isCosmic {
  # xserver.nix counts greetd as a display manager, so LightDM stays off.
  services.desktopManager.cosmic.enable = true;
  services.displayManager.cosmic-greeter.enable = true;

  # Overrides of nixpkgs' COSMIC defaults; gvfs, gnome-keyring, accounts-daemon
  # and qt5ct stay, as COSMIC needs them.
  services = {
    # Its renicing and CFS profiles fight GameBoost and system-tuning.
    system76-scheduler.enable = false;

    # Always-on mDNS responder; nothing here needs .local names or discovery.
    avahi.enable = false;

    # logind already handles the power button, lid and suspend keys.
    acpid.enable = false;

    # Its demo agent runs all session for unused location features.
    geoclue2.enable = false;

    # Only useful with two GPUs.
    switcherooControl.enable = lib.length host.gpu > 1;
  };

  # gnome-keyring's SSH agent: socket-started on first use instead of at login.
  systemd.user.services.gcr-ssh-agent.wantedBy = lib.mkForce [ ];
}
