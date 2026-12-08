{ host, lib, ... }:

let
  addonUrl = name:
    "https://addons.mozilla.org/firefox/downloads/latest/${name}/latest.xpi";

  # RX 6000+, RTX 30+ and Intel Xe+ decode AV1; set false for older GPUs (check
  # `vainfo`). No detected GPU counts as no AV1.
  gpuDecodesAv1 = host.gpu != [ ];
in
{
  programs.firefox = {
    enable = true;

    policies = {
      AppAutoUpdate = false;
      BackgroundAppUpdate = false;

      DisableFirefoxStudies = true;
      DisableFirefoxScreenshots = true;
      DisableForgetButton = true;
      DisableMasterPasswordCreation = true;
      DisableProfileImport = true;
      DisableProfileRefresh = true;
      DisableSetDesktopBackground = true;
      DisablePocket = true;
      DisableTelemetry = true;
      DisableFormHistory = true;
      DisablePasswordReveal = true;

      BlockAboutConfig = false;
      DontCheckDefaultBrowser = true;

      # Laptops keep captive-portal checks for hotel/cafe Wi-Fi logins.
      CaptivePortal = lib.mkIf (!host.isLaptop) false;

      # No AI features, so no models are downloaded or run; local translation stays.
      AIControls = {
        Default.Value = "blocked";
        Translations.Value = "available";
      };

      # No sponsored tiles or stories on the new tab page.
      FirefoxHome = {
        SponsoredTopSites = false;
        SponsoredStories = false;
        Stories = false;
      };

      # No onboarding or recommendation messages.
      UserMessaging = {
        ExtensionRecommendations = false;
        FeatureRecommendations = false;
        UrlbarInterventions = false;
        SkipOnboarding = true;
        MoreFromMozilla = false;
      };

      # Address bar keystrokes stay off Mozilla's online suggestion service.
      FirefoxSuggest = {
        SponsoredSuggestions = false;
        OnlineEnabled = false;
      };

      ExtensionSettings = {
        "uBlock0@raymondhill.net" = {
          install_url = addonUrl "ublock-origin";
          installation_mode = "force_installed";
          private_browsing = true;
        };

        "jid1-ZAdIEUB7XOzOJw@jetpack" = {
          install_url = addonUrl "duckduckgo-for-firefox";
          installation_mode = "force_installed";
          private_browsing = true;
        };

        "{74145f27-f039-47ce-a470-a662b129930a}" = {
          install_url = addonUrl "clearurls";
          installation_mode = "force_installed";
          private_browsing = true;
        };
      };
    };

    profiles.default = {
      id = 0;
      name = "default";
      isDefault = true;

      settings = {
        "browser.startup.homepage" = "https://duckduckgo.com";

        # Save the session every 60 s, not 15 s; a crash can lose a minute of tabs.
        "browser.sessionstore.interval" = 60000;

        # Fewer content processes (Fission stays on): new-site tabs open a bit
        # slower, and a hung tab can stall its site's other tabs.
        "dom.ipc.processPrelaunch.fission.number" = 1;
        "browser.newtab.preload" = false;
        "dom.ipc.processCount.webIsolated" = 1;
        "dom.ipc.processCount" = 4;

        # Unload tabs under 10% MemAvailable (off on Linux upstream), not swap to zram.
        "browser.tabs.unloadOnLowMemory" = true;
        "browser.low_commit_space_threshold_percent" = 10;

        # Older back/forward pages reload.
        "browser.sessionhistory.max_total_viewers" = 2;

        # No speculative prefetching or connections.
        "network.prefetch-next" = false;
        "network.dns.disablePrefetch" = true;
        "network.http.speculative-parallel-limit" = 0;
        "browser.urlbar.speculativeConnect.enabled" = false;
        "browser.places.speculativeConnect.enabled" = false;

        # Nothing to fetch for the new-tab weather widget or region lookups.
        "browser.newtabpage.activity-stream.feeds.weatherfeed" = false;
        "browser.newtabpage.activity-stream.showWeather" = false;
        "browser.region.update.enabled" = false;

        # Else sites send AV1 anyway and the CPU decodes it; this gets VP9/H.264.
        "media.av1.enabled" = lib.mkIf (!gpuDecodesAv1) false;
      };
    };
  };
}
