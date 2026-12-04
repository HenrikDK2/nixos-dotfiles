{ config, lib, ... }:

lib.mkIf (config.dotfiles.desktop == "cosmic") {
  # cosmic-greeter runs under greetd, which xserver.nix already counts as a
  # display manager, so LightDM stays off without a guard here.
  services.desktopManager.cosmic.enable = true;
  services.displayManager.cosmic-greeter.enable = true;

  # Overrides of the defaults nixpkgs' COSMIC module turns on. What is kept
  # COSMIC needs: gvfs (trash and mounts in COSMIC Files), gnome-keyring (the
  # secret service, Plasma's KWallet counterpart), accounts-daemon (the
  # greeter's user list), and the qt5ct platform theme.
  services = {
    # Renices foreground/background processes and applies CFS latency
    # profiles: it fights GameBoost (games at nice -11, cgroup weights) and
    # the latency and system-tuning settings.
    system76-scheduler.enable = false;

    # mDNS responder, always running and listening on the network; nothing
    # here needs .local names or service discovery (Plasma runs without it).
    avahi.enable = false;

    # logind already handles the power button, lid and suspend keys.
    acpid.enable = false;

    # Off under Plasma too: its demo agent runs all session for location
    # (automatic timezone, sunrise-based theme switching) that isn't used.
    geoclue2.enable = false;

    # GPU switching daemon; it only has something to do with two GPUs.
    switcherooControl.enable = lib.length config.dotfiles.hardware.gpu > 1;
  };

  # gnome-keyring's SSH agent: started by its socket on the first ssh/ssh-add
  # instead of at every login. The socket stays and still sets SSH_AUTH_SOCK.
  systemd.user.services.gcr-ssh-agent.wantedBy = lib.mkForce [ ];
}
