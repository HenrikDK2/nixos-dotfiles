{ ... }:

let
  addonUrl = name:
    "https://addons.mozilla.org/firefox/downloads/latest/${name}/latest.xpi";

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

      CaptivePortal = false;

      AIControls = {
        Default.Value = "blocked";
        Translations.Value = "available";
      };

      FirefoxHome = {
        SponsoredTopSites = false;
        SponsoredStories = false;
        Stories = false;
      };

      UserMessaging = {
        ExtensionRecommendations = false;
        FeatureRecommendations = false;
        UrlbarInterventions = false;
        SkipOnboarding = true;
        MoreFromMozilla = false;
      };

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

        "browser.sessionstore.interval" = 60000;

        "dom.ipc.processPrelaunch.fission.number" = 1;
        "browser.newtab.preload" = false;
        "dom.ipc.processCount.webIsolated" = 1;
        "dom.ipc.processCount" = 4;

        "browser.tabs.unloadOnLowMemory" = true;
        "browser.low_commit_space_threshold_percent" = 10;

        "browser.sessionhistory.max_total_viewers" = 2;

        "network.prefetch-next" = false;
        "network.dns.disablePrefetch" = true;
        "network.http.speculative-parallel-limit" = 0;
        "browser.urlbar.speculativeConnect.enabled" = false;
        "browser.places.speculativeConnect.enabled" = false;

        "browser.newtabpage.activity-stream.feeds.weatherfeed" = false;
        "browser.newtabpage.activity-stream.showWeather" = false;
        "browser.region.update.enabled" = false;
      };
    };
  };
}
