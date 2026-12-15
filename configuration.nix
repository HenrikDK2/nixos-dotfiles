{ importAll, ... }:

{
  imports = importAll ./system;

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
