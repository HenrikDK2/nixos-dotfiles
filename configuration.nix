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
    zerotier = {
      enable = false;
      networks = [ ]; # Add your 16-character ZeroTier network IDs here.
    };
  };
}
