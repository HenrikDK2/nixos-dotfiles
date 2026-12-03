{ osConfig, lib, ... }:

let
  addonUrl = name:
    "https://addons.mozilla.org/firefox/downloads/latest/${name}/latest.xpi";

  # Assumes a current GPU generation, all of which decode AV1 in hardware:
  # AMD RX 6000 and newer, NVIDIA RTX 30 and newer, Intel 11th gen (Xe) and
  # newer. Older ones (RX 5000, Vega, Raven/Renoir APUs, GTX/RTX 20, Intel
  # 10th gen and older) don't; set this to false there (check for AV1 in
  # `vainfo`). With no GPU detected, AV1 is turned off as for those.
  gpuDecodesAv1 = osConfig.dotfiles.hardware.gpu != [ ];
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

      # Desktops only: no detectportal.firefox.com requests at startup and on
      # every network change. Laptops keep Firefox's default (on, not locked)
      # so hotel/cafe Wi-Fi login pages are still detected.
      CaptivePortal = lib.mkIf (osConfig.dotfiles.hardware.formFactor != "laptop") false;

      # Block every AI feature (sidebar chatbot, link-preview summaries, smart
      # tab groups, PDF alt text, speech recognition), so no models are
      # downloaded or run. Local translations stay available.
      AIControls = {
        Default.Value = "blocked";
        Translations.Value = "available";
      };

      # New tab page: no sponsored tiles or story feeds to fetch and render.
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

      # Address bar: no sponsored suggestions, and keystrokes are not sent
      # to Mozilla's online suggestion service.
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

        # Write the session (open tabs) at most once a minute instead of every
        # 15 s; a crash can lose up to a minute of tab changes.
        "browser.sessionstore.interval" = 60000;

        # Fewer content processes: 1 spare instead of 3, no preloaded new tab,
        # and one process per site instead of up to 4 (Fission stays on). A
        # tab for a new site opens a little slower, and a hung tab can stall
        # its site's other tabs.
        "dom.ipc.processPrelaunch.fission.number" = 1;
        "browser.newtab.preload" = false;
        "dom.ipc.processCount.webIsolated" = 1;
        "dom.ipc.processCount" = 4;

        # Unload tabs when MemAvailable drops below 10% (off on Linux
        # upstream), typically during a game; better than swapping them to zram.
        "browser.tabs.unloadOnLowMemory" = true;
        "browser.low_commit_space_threshold_percent" = 10;

        # Keep 2 pages in the back/forward cache; older ones reload.
        "browser.sessionhistory.max_total_viewers" = 2;

        # No speculative work: link prefetch, DNS prefetch, and connections
        # opened on hover or while typing in the address bar.
        "network.prefetch-next" = false;
        "network.dns.disablePrefetch" = true;
        "network.http.speculative-parallel-limit" = 0;
        "browser.urlbar.speculativeConnect.enabled" = false;
        "browser.places.speculativeConnect.enabled" = false;

        # Nothing to fetch for the new-tab weather widget or region lookups.
        "browser.newtabpage.activity-stream.feeds.weatherfeed" = false;
        "browser.newtabpage.activity-stream.showWeather" = false;
        "browser.region.update.enabled" = false;

        # Without hardware AV1 decode, sites like YouTube send AV1 anyway and
        # it is decoded on the CPU; turning AV1 off makes them send VP9 or
        # H.264, which the GPU decodes.
        "media.av1.enabled" = lib.mkIf (!gpuDecodesAv1) false;
      };
    };
  };
}
