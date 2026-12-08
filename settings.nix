{
  # "stilra", "plasma" or "cosmic"
  desktop = "stilra";

  # display.scale = 1.25;  # default: Stilra 1.15, Plasma by resolution

  users.henrik = {
    initialPassword = "1234";
    groups = [ "networkmanager" "wheel" ];

    git = {
      name = "HenrikDK2";
      email = "30632653+HenrikDK2@users.noreply.github.com";
    };

    # Any of: gaming, development, media, communication, downloads
    bundles = [ "gaming" "development" "media" "communication" "downloads" ];
  };
}
