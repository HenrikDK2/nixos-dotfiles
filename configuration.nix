{ importAll, ... }:

{
  imports = importAll ./system;

  host = {
    name = "nixos";
    primaryUser = "henrik";
    gpus = [ "amd" ];
    formFactor = "desktop";
    bluetooth = false;
    displayScale = 1.15;
    buildCores = 6;
  };

  accounts.henrik = {
    profile = "stilra";
    initialPassword = "1234";
    groups = [ "networkmanager" "wheel" ];

    git = {
      name = "HenrikDK2";
      email = "30632653+HenrikDK2@users.noreply.github.com";
    };

    smb.enable = true;

    zerotier = {
      enable = true;
      autoStart = false;
      networks = [ "f3797ba7a838c412" ];
    };
  };
}
