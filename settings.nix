{
  # "stilra", "plasma", or "cosmic"
  desktop = "stilra";

  # Stilra starts at scale 1.15. Plasma derives scale from pixel count
  # (2560x1440: 1.0, 5120x1440: 1.15). To set a fixed scale:
  # display.scale = 1.25;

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
