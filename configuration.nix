{ importAll, ... }:

{
  imports = importAll ./system ++ [ ./home/profiles/stilra/system.nix ];

  users.users.henrik = {
    isNormalUser = true;
    initialPassword = "1234";
    extraGroups = [ "networkmanager" "wheel" ];
  };

  home-manager.users.henrik = {
    imports = [ ./home ./home/profiles/stilra ];

    programs.git.settings.user = {
      name = "HenrikDK2";
      email = "30632653+HenrikDK2@users.noreply.github.com";
    };
  };
}
