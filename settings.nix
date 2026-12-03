# The one file to edit. Everything about the machine itself (laptop or
# desktop, GPU vendor, where this checkout lives) is detected at build time.
{
  # "plasma" or "cosmic"
  desktop = "plasma";

  users.henrik = {
    # Only for the first login, when the account is created; set your own
    # password with `passwd` afterwards.
    initialPassword = "1234";
    groups = [ "networkmanager" "wheel" ];

    git = {
      name = "HenrikDK2";
      email = "30632653+HenrikDK2@users.noreply.github.com";
    };

    # Any of: gaming, development, media, communication, downloads
    bundles = [ "gaming" "development" "media" "communication" "downloads" ];
  };

  # Another user:
  # users.alice = {
  #   initialPassword = "changeme";
  #   bundles = [ "media" ];
  # };
}
