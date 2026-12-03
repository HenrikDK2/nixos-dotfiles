# CPU and RAM plan

A plan for cutting the CPU time and RAM that this config spends on things nobody is using. Nothing here is applied yet. The rules it follows:

- No application is replaced. Each one is trimmed to what it is used for here.
- Anything that has to exist but is only needed now and then starts on demand (socket, D-Bus, path or timer activation, or a GameBoost hook) and stops again on its own. Nothing needs a manual step.
- Nothing in [latency.md](latency.md) gets worse. The one latency switch touched here (`threadIrqs`) is left as the user's call.

Versions checked (flake.lock of 2026-11): nixpkgs 27.05pre1133370, kernel 7.3 (CachyOS), systemd 262, Plasma 6.8.3, KDE Frameworks 6.32, KDE Gear 26.08.3, PipeWire 1.6.11, WirePlumber 0.5.19, NetworkManager 1.58.1, fwupd 2.1.10.

How it was checked: the real flake was evaluated read-only, with the private `nixos-x86-64-v3-repo` input replaced by a stub (it could not be fetched), and option values were read from the result. File contents of packages (unit files, default configs, kded plugin metadata, autostart entries) were read from cache.nixos.org without building anything. Upstream sources were read at the locked revisions. There was no live machine, so **every MB and CPU figure is an estimate**, and a few items say to check the machine first.

## Where it goes today

Rough idle footprint after login, largest first:

| What | RAM (est.) | Started by | Note |
|---|---|---|---|
| Steam client + steamwebhelper | 0.6–1.2 GB | login autostart | Games run in Steam's cgroup. |
| Firefox | 0.6–2.5 GB | on demand | Keeps 3 spare content processes and a preloaded new tab. |
| Discord | 0.5–1 GB | login autostart | Can spawn a speech-dispatcher daemon. |
| Thunderbird | 0.25–0.5 GB | login autostart | Gloda indexes every message in the background. |
| plasmashell, KWin, Xwayland | 0.45–0.8 GB | session | Tray auto-adds default applets that plasma-manager never lists. |
| kded6 and its modules | 60–110 MB | session | About 25 modules autoload; about a dozen have nothing to do here. |
| Other Plasma helpers | 250–400 MB | session | Includes kwrited, xembedsniproxy, the GTK portal. |
| cupsd + colord | 20–30 MB | **all session** | Plasma's print-manager keeps cupsd from idle-exiting; cupsd wakes colord. |
| fwupd | 30–80 MB | **~2 h every day** | The daily refresh wakes it, and it stays for its 7200 s idle timeout. |
| nix-daemon | 10–30 MB | **every boot** | Home Manager activation at boot starts it, and it never exits. |

CPU at idle is low already: gameboostd is event-driven, and the maintenance timers are age- and game-gated. The CPU left to win is in four places:

- **Every boot and login:** a full Home Manager and plasma-manager activation on the greeter's critical path, plus a splash, DrKonqi's journal scan, the Steam config patcher and several no-op one-shots.
- **Per event:** per-packet cgroup IP accounting, per-context-switch PSI accounting, KWin's shake-cursor check on every mouse movement, and an IRQ thread wake-up per interrupt.
- **Background apps:** Tidal's 500 ms poll with throttling disabled, Thunderbird's indexer, Firefox's speculative connections, and the Look launcher's 500 ms clipboard poll.
- **Maintenance:** the daily auto-upgrade re-evaluates the whole system even when `flake.lock` did not change.

Already done, so not proposed again: event-driven gameboostd; age- and game-gated maintenance in `background.slice`; CUPS socket activation; wpa_supplicant and accounts-daemon on D-Bus; ModemManager, geoclue, orca, speechd and systemd-oomd off; KRunner, Discover and others excluded; the kunifiedpush, gmenudbusmenuproxy and kaccess masks; Baloo indexing off; ksycoca rebuilt only on change; man cache built at build time; watchdogs off; KSM off; MGLRU min_ttl; zswap off in front of zram.

## Phase 1: on demand instead of always on (nothing visible changes)

### 1.1 cupsd and colord only while printing

The print-manager kded module holds a CUPS event subscription from login, so the socket-activated `cupsd -l` never reaches its idle exit, and cupsd wakes colord, which never exits. This is why GameBoost's `start.sh` has to stop CUPS for games. Without the module, cups.socket still starts cupsd for any print dialog or `lp`, and cupsd exits about a minute after it goes idle.

```nix
# home/programs/desktop/plasma/config.nix, kded5rc
Module-printmanager.autoload = false;

# system/modules/desktop.nix
# cupsd.nix turns colord on with mkDefault; KWin does display ICC itself, and
# colord-kde's kded module is X11-only.
services.colord.enable = false;
```

- **Saves:** about 20–30 MB for the whole session. `stop_cups` in GameBoost then usually has nothing to stop; keep it as a safety net.
- **Loses:** Plasma pop-ups for low ink/toner, new printers and job progress, and colord printer profiles. Printing, queues and the Printers settings page keep working.

### 1.2 No GTK portal in Plasma

plasma-workspace's `kde-portals.conf` says `Settings=kde;gtk;`, so xdg-desktop-portal starts the GTK backend (GTK3 + dconf) and keeps it for the session. A system copy in `/etc/xdg` wins:

```nix
# system/modules/desktop.nix
xdg.portal.config.kde = {
  default = "kde";
  "org.freedesktop.impl.portal.Settings" = "kde";
  "org.freedesktop.impl.portal.Secret" = "kwallet";
  "org.freedesktop.impl.portal.Notification" = "plasmanotify";
};
```

- **Saves:** about 20–35 MB.
- **Loses:** only sandboxed GTK apps lose the `org.gnome.*` keys. No Flatpaks are installed. Host GTK apps read the `settings.ini` that kde-gtk-config writes.

### 1.3 fwupd exits after its job

`fwupd-refresh` starts the daemon once a day. It loads every plugin, probes every device, then stays for `IdleTimeout`, which is 7200 s in fwupd 2.1.10 (checked in `libfwupdplugin.so`). Discover is excluded, so nothing shows the result except `fwupdmgr`.

```nix
# system/modules/fwupd.nix, inside the mkIf
services.fwupd.daemonSettings = {
  IdleTimeout = 120;
  DisabledPlugins = [ "modem_manager" ];   # ModemManager is off
};

# system/services/gameboost/maintenance.nix (optional): weekly instead of daily
(lib.mkIf config.services.fwupd.enable (gated "fwupd-refresh" week))
```

- **Saves:** 30–80 MB for about 2 h a day becomes about 2 minutes. Weekly refreshes skip 6 of 7 daemon starts.
- **Loses:** a second `fwupdmgr` command more than 2 minutes after the first re-probes devices (a few seconds). With the weekly refresh, new firmware metadata shows up up to a week later.

### 1.4 Home Manager activation at boot only when the generation changed

`home-manager-henrik.service` runs the full activation at every boot: `sh -el`, link checks, the gcroot through nix-daemon, plasma-manager rewriting about 40 KDE rc files, and the tidal, faugus and qBittorrent snippets. It is ordered `Before=systemd-user-sessions.service`, so it delays the greeter, and it is why nix-daemon is resident all session. Home files are persistent symlinks, so a plain reboot changes nothing. HM's own gcroot records which generation is active.

```nix
# home/users/henrik.nix (add config and pkgs to the arguments)
systemd.services."home-manager-${username}".serviceConfig.ExecCondition =
  let gen = config.home-manager.users.${username}.home.activationPackage; in
  "${pkgs.writeShellScript "hm-generation-changed" ''
    [ "$(readlink -f "$HOME/.local/state/home-manager/gcroots/current-home" 2>/dev/null)" != ${gen} ]
  ''}";
```

- **Still runs automatically:**
  - On `nixos-rebuild switch`, because the unit changes and is restarted.
  - On the first boot after the auto-upgrade's `nixos-rebuild boot`, and on booting a different generation, because the gcroot differs.
  - After a half-finished activation, because the gcroot is written last.
- **Saves:** about 1–3 s of CPU per boot, off the greeter's critical path, plus nix-daemon's 10–30 MB until something actually uses nix.
- **Loses:** settings changed in the GUI, and managed files deleted by hand, are put back at the next generation change instead of at the next boot.

### 1.5 Steam config patcher only when its config changed

The patcher runs Python at every login. Stamp the config's store path after a run that wasn't skipped because Steam was running:

```nix
# home/programs/gaming/steam.nix
systemd.user.services.steam-config-patcher.Service = let
  # cfg is the steam-config-patcher-cfg store path from the unit's ExecStart
  id = builtins.hashString "sha256" (toString config.systemd.user.services.steam-config-patcher.Service.ExecStart);
  stamp = "%S/steam-config-patcher.stamp";
in {
  ExecCondition = "${pkgs.runtimeShell} -c '[ \"$(cat ${stamp} 2>/dev/null)\" != ${id} ]'";
  ExecStartPost = "${pkgs.runtimeShell} -c '${pkgs.procps}/bin/pgrep -u $UID -x steam >/dev/null || echo ${id} > ${stamp}'";
};
```

If referring to the unit's own `ExecStart` recurses, hash the steam config instead (`config.programs.steam.config`).

- **Saves:** about 0.2–1 s of CPU and a 30–40 MB transient process per login.
- **Loses:** if Steam itself reverts a patched value, it is not put back until the config changes. Delete the stamp to force a run.

### 1.6 Login and boot one-shots that do nothing here

| Unit | Why it does nothing | Change |
|---|---|---|
| `kwrited` (resident) | Only shows `wall`/`write` messages; it is the only one in this list that stays running. | Hide the autostart entry (below). |
| fallback session restore | The session starts empty (`startWithEmptySession`). | Hide the autostart entry. |
| `xdg-user-dirs` | The folders already exist. | Hide the autostart entry. |
| `kde-baloo.service` | Indexing is off; it only runs its `ExecCondition`. | `systemd.user.services.kde-baloo.enable = false;` |
| `plasma-startupsound` | A Qt process for a login sound. | `systemd.user.services.plasma-startupsound.enable = false;` |
| `NetworkManager-dispatcher` at boot | It is D-Bus activated anyway. | `systemd.services.NetworkManager-dispatcher.wantedBy = lib.mkForce [ ];` |
| `post-boot`, `network-local-commands`, `linger-users` | Empty scripts (no power-up commands, no local commands, no lingering users). | `systemd.services.<name>.enable = false;`, with a comment saying why |

The autostart entries use the same `Hidden=true` override pattern as `look.desktop`:

```nix
# home/modules/autostart.nix, xdg.configFile
"autostart/kwrited-autostart.desktop".text = "[Desktop Entry]\nType=Service\nName=KDE Write Daemon\nHidden=true\n";
"autostart/org.kde.plasma-fallback-session-restore.desktop".text = "[Desktop Entry]\nType=Application\nName=Plasma Session Restore\nHidden=true\n";
"autostart/xdg-user-dirs.desktop".text = "[Desktop Entry]\nType=Application\nName=User folders update\nHidden=true\n";
```

- **Saves:** kwrited's 8–12 MB, plus 5–7 short-lived processes per login.
- **Loses:**
  - wall messages no longer pop up in Plasma.
  - Deleted XDG folders are not recreated.
  - Baloo can't be turned back on from System Settings without removing the mask.

### 1.7 DNS without a dispatcher script

`insertNameservers` installs `dispatcher.d/02overridedns`, which runs a bash, sed and grep chain on every NetworkManager event (link up and down, DHCP renewals). NetworkManager already writes through openresolv (`rc-manager=resolvconf`), and openresolv can put the same servers first itself:

```nix
# system/modules/network.nix: drop insertNameservers, then
networking.resolvconf.extraConfig = "name_servers='1.1.1.1 1.0.0.1'";
```

Cloudflare stays first, followed by the DHCP servers, as now. Check `/etc/resolv.conf` after switching.

### 1.8 Ethernet without the login script

The `connect-ethernet` user service brings up profiles that already have `autoconnect=yes`. NetworkManager does that by itself; the script only helps once NetworkManager has given up after its 4 default retries. Make NetworkManager retry forever and remove `home/services/auto-connect-ethernet`:

```nix
# system/modules/network.nix
networking.networkmanager.settings.main."autoconnect-retries-default" = 0;   # 0 = forever
```

- **Loses:** a profile that was disconnected by hand stays down until it is activated by hand. Test an unplug and replug once before deleting the script.

### 1.9 Auto-upgrade skips identical inputs

`main.sh` prints "flake.lock unchanged" and then still runs `nixos-rebuild boot`, which is a full NixOS and Home Manager evaluation (20–60 s of CPU, a 1.5–3 GB peak) for the same result. Compare against a copy saved after the last *successful* upgrade, so a failed build is still retried:

```bash
# system/services/auto-update/main.sh, after the commit block (add diffutils to runtimeInputs)
if cmp -s "$flake/flake.lock" /var/lib/nixos-upgrade.lock; then
  echo "Inputs unchanged since the last upgrade; skipping."
  schedule_check $((EPOCHSECONDS + gate_min_age))
  exit 1
fi
```

```nix
# system/services/auto-update/default.nix, postStart (after a successful build)
cp ${flakeDir}/flake.lock /var/lib/nixos-upgrade.lock.tmp && mv /var/lib/nixos-upgrade.lock.tmp /var/lib/nixos-upgrade.lock
```

- **Loses:** local edits that were never rebuilt by hand are applied by the next upgrade that changes an input, not by the next daily run. Optionally, raise `gate_min_age` from 1 day to 3 days or a week, which cuts upgrade CPU by 2/3 to 6/7 but delays security fixes.

### 1.10 Steam only on AC on laptops

Desktops are unaffected. On a laptop on battery, Steam's 0.5–0.9 GB is not started at login:

```nix
# home/modules/autostart.nix
xdg.configFile."systemd/user/app-steam@autostart.service.d/ac.conf".text = ''
  [Unit]
  ConditionACPower=true
'';
```

## Phase 2: trim what always-running processes load

### 2.1 kded modules with nothing to do here

All of these autoload (checked from each plugin's embedded metadata), and none of their features are used:

```nix
# home/programs/desktop/plasma/config.nix, kded5rc (next to the existing three)
Module-appmenu.autoload = false;                     # global menu: no widget, gmenudbusmenuproxy masked
Module-baloosearchmodule.autoload = false;           # Baloo is off
Module-browserintegrationreminder.autoload = false;  # nags to install a browser extension
Module-screenreader.autoload = false;                # orca is off
Module-donationmessage.autoload = false;             # yearly donation pop-up
Module-smbwatcher.autoload = false;                  # no Samba
Module-remotenotifier.autoload = false;              # remote:/ folder watcher
Module-wpad_detector.autoload = false;               # proxy auto-detect lookups on network changes
Module-lookandfeelautoswitcher.autoload = false;     # fixed Breeze Dark
Module-plasma_accentcolor_service.autoload = false;  # accent colour from wallpaper
Module-geotimezoned.autoload = false;                # geoclue is off
Module-freespacenotifier.autoload = false;           # 1-minute timer for a low-disk warning
```

- **Saves:** about 5–15 MB in kded6, one Xwayland client (appmenu), 1,440 wakeups a day (freespacenotifier), and DNS lookups on network changes.
- **Loses:** the low-disk-space notification and WPAD proxy auto-detection. Check afterwards with `qdbus org.kde.kded6 /kded org.kde.kded6.loadedModules`.

### 2.2 Packages Plasma adds that aren't used

```nix
# system/modules/desktop.nix, environment.plasma6.excludePackages
plasma-browser-integration   # Firefox has no native-messaging host for it; Firefox's own MPRIS stays
dolphin-plugins              # git/svn status runs in every repo Dolphin opens; Mount ISO menu
```

```nix
# system/modules/desktop.nix
services.desktopManager.plasma6.enableQt5Integration = false;   # no Qt5 apps installed
```

- **Loses:** git emblems and Mount ISO in Dolphin. A future Qt5 app would look unthemed.

### 2.3 Login splash, DrKonqi and coredumps

The splash is a QML process that animates while Steam, Discord and Thunderbird start:

```nix
# home/programs/desktop/plasma/workspace.nix
programs.plasma.workspace.splashScreen = { engine = "none"; theme = "None"; };
```

`system-tuning` sets `kernel.core_pattern = "|/dev/null"`, so no crash ever produces a dump. Even so, systemd-coredump's socket, DrKonqi's journal scan at every login, its hourly Sentry upload timer and path watch, and its weekly cleanup are all armed. Turning them off matches what already happens:

```nix
# system/modules/desktop.nix
systemd.coredump.enable = false;
systemd.user.services.drkonqi-coredump-pickup.enable = false;
systemd.user.sockets.drkonqi-coredump-launcher.enable = false;
systemd.user.paths.drkonqi-sentry-postman.enable = false;
systemd.user.timers.drkonqi-sentry-postman.enable = false;
systemd.user.timers.drkonqi-coredump-cleanup.enable = false;
```

With `coredump.enable = false`, NixOS sets `core_pattern` to `core` with mkDefault. The system-tuning value still wins today. If system-tuning is folded into `boot.kernel.sysctl` (2.11), keep `"kernel.core_pattern" = lib.mkForce "|/dev/null";`.

If crash dumps are wanted instead, do the opposite:

- drop the `core_pattern` line;
- cap the size so a multi-GB game doesn't cost minutes of zstd: `systemd.coredump.settings.Coredump = { ProcessSizeMax = "2G"; ExternalSizeMax = "2G"; MaxUse = "4G"; };`

What each part saves:

- **Splash:** 0.3–1.5 s of CPU and a 60–100 MB transient process per login.
- **DrKonqi units:** a journal-scanning process per login, plus an hourly timer.

### 2.4 Audio graph: monitors and modules for hardware that isn't there

WirePlumber's main profile loads libcamera (camera manager, IPA modules, a probe of media devices) on top of V4L2. It also loads the Bluetooth monitors although Bluetooth is off, and an ALSA MIDI bridge. PipeWire loads an X11 bell module (kaccess is already masked, so bells are silent anyway) and watches D-Bus for jackdbus.

```nix
# system/modules/audio.nix (add config and lib to the arguments)
services.pipewire.wireplumber.extraConfig."90-trim-monitors"."wireplumber.profiles".main =
  { "monitor.libcamera" = "disabled"; "monitor.alsa-midi" = "disabled"; }
  // lib.optionalAttrs (!config.hardware.bluetooth.enable) { "hardware.bluetooth" = "disabled"; };

services.pipewire.extraConfig.pipewire."90-trim"."context.properties" = {
  "module.x11.bell" = false;
  "module.jackdbus-detect" = false;
};
```

- **Saves:** 5–15 MB, a libcamera thread, one Xwayland client, and a startup probe at every login.
- **Keeps:** USB webcams (they use V4L2). Turning Bluetooth on brings its monitor back automatically.
- **Doesn't touch:** quantum and latency.

### 2.5 KWin effects that only animate, and one that runs on every mouse movement

`shakecursor` inspects every pointer-motion event: thousands per second with a 1–8 kHz mouse, games included. The others are scripted effects, each with its own JS engine inside KWin. `fullscreen` animates every game's fullscreen switch.

```nix
# home/programs/desktop/plasma/kwin.nix, programs.plasma.kwin.effects
shakeCursor.enable = false;
dimAdminMode.enable = false;
zoom.enable = false;            # optional: Meta+= zoom

# home/programs/desktop/plasma/config.nix, kwinrc.Plugins
fullscreenEnabled = false;
maximizeEnabled = false;        # mastertile_effect animates tiling itself
windowapertureEnabled = false;
loginEnabled = false;
logoutEnabled = false;
sessionquitEnabled = false;
startupfeedbackEnabled = false;
# optional: dialogparentEnabled, frozenappEnabled, fadingpopupsEnabled = false;
```

- **Saves:** 5–15 MB in kwin_wayland and the per-event shake check.
- **Loses:** those animations and the bouncing launch cursor. Blur, the tiling script and the tiling effect stay.

### 2.6 System tray and task manager

plasma-manager writes `extraItems` but never `knownItems`, so Plasma auto-adds every default applet it hasn't seen before. Possible extras include the camera indicator (a PipeWire client), the print manager (a CUPS subscription), the battery, brightness, weather and dwell-click applets, and more. Listing them as known keeps the tray exactly as declared. The Bluetooth applet loads although bluedevil isn't installed.

```nix
# home/programs/desktop/plasma/panels.nix, systemTray
settings.General.knownItems = [
  "org.kde.plasma.battery" "org.kde.plasma.brightness" "org.kde.plasma.cameraindicator"
  "org.kde.plasma.clipboard" "org.kde.plasma.devicenotifier" "org.kde.plasma.dwellclicker"
  "org.kde.plasma.keyboardindicator" "org.kde.plasma.keyboardlayout" "org.kde.kscreen"
  "org.kde.plasma.manage-inputmethod" "org.kde.plasma.mediacontroller" "org.kde.plasma.networkmanagement"
  "org.kde.plasma.notifications" "org.kde.plasma.printmanager" "org.kde.plasma.volume"
  "org.kde.plasma.weather" "org.kde.plasma.bluetooth"
];
# and in items.extra: drop "org.kde.plasma.bluetooth" (Bluetooth is off), and add
# "org.kde.plasma.battery" only when helpers.isLaptop

# iconTasks: hover thumbnails are a KWin screencast stream per hovered task
appearance = { showTooltips = false; highlightWindows = false; indicateAudioStreams = false; };
```

- **Saves:** 10–40 MB in plasmashell, depending on what was auto-added. Check `extraItems` in `~/.config/plasma-org.kde.plasma.desktop-appletsrc` first.
- **Loses (task manager):** hover previews and the speaker badge on task icons. The volume applet still mutes per app.

### 2.7 Apps

| App | Change | Saves | Loses |
|---|---|---|---|
| Discord | Overlay `discord = prev.discord.override { withTTS = false; };` (`useGlobalPkgs`, so the autostart entry and the menu both pick it up) | 10–30 MB: no speech-dispatcher daemon | `/tts` is not spoken |
| Tidal Hi-Fi | jq filter: `.api = false \| .disableBackgroundThrottle = false \| .updateFrequency = 1000` | HTTP server (5–15 MB); half the 500 ms DOM polling; hidden-window timers throttled (playing audio is never throttled) | Local HTTP API (Stream Deck-style tools); MPRIS position updates every 1 s |
| Thunderbird | In `policies.Preferences` (`Status = "default"`): `mailnews.database.global.indexer.enabled = false`, `mail.chat.enabled = false`, `mail.shell.checkDefaultClient = false`. Delete the dead `programs.thunderbird.settings` block (no HM profiles are declared, so it is never written). | Indexing bursts after every mail batch, 20–80 MB, a 50–500 MB sqlite file | Global search; Quick Filter and folder search stay. Chat. |
| Firefox | `profiles.default.settings`, below | 70–150 MB idle, more with many tabs | New sites open 50–150 ms slower |
| Faugus | jq: `.["automatic-updates"] = "False" \| .["auto-close-on-launch"] = "True"` | 1–5 s of CPU and network per launch; 80–130 MB during play | umu runtime stops self-updating (turn it on now and then); reopen the launcher after a game |
| qBittorrent | Merge keys into the *existing* config with crudini (the seed is copied with `cp -n`, so changes to it never arrive), only while qBittorrent isn't running, below | RSS during transfers drops from GBs of mapped files to about 100–300 MB; fewer timers | Peer flags, LAN peer discovery, speed graph |
| Zed | `programs.zed-editor` with `userSettings` (merged into the mutable settings.json): `telemetry = { diagnostics = false; metrics = false; }; disable_ai = true; git.inline_blame.enabled = false;` | git blame on every cursor move; per-keystroke prediction requests; telemetry | Inline blame (still available as a command), AI features |
| Steam | `xdg.dataFile."Steam/steam_dev.cfg".text = "unShaderBackgroundProcessingThreads 4\n";` | Caps background fossilize_replay at 4 workers (each 100–500 MB) | Shader backlogs finish later. Undocumented Valve setting. |
| Steam, Discord | Autostart `Exec`: add `>/dev/null 2>&1` | journald writes for Steam's constant console output | Steam keeps its own logs in `~/.local/share/Steam/logs` |
| Look | In the v3 repo's lookapp override: remove `linows_backend::clipboard::start_monitor();` (or raise `POLL_MS` from 500 to 2000) with `substituteInPlace --replace-fail` | 2 wakeups/s in Look, plus 2 clipboard transfers/s in whichever app owns the clipboard | Look's clipboard history (Klipper keeps 1 item anyway) |

Firefox (upstream Linux defaults: 3 spare Fission processes, a preloaded new tab, up to 4 processes per site, low-memory tab unloading off):

```nix
"dom.ipc.processPrelaunch.fission.number" = 1;
"browser.newtab.preload" = false;
"dom.ipc.processCount.webIsolated" = 1;
"dom.ipc.processCount" = 4;
"browser.tabs.unloadOnLowMemory" = true;              # off on Linux upstream
"browser.low_commit_space_threshold_percent" = 10;    # unload when MemAvailable < 10%
"browser.sessionhistory.max_total_viewers" = 2;
"network.prefetch-next" = false;
"network.dns.disablePrefetch" = true;
"network.http.speculative-parallel-limit" = 0;
"browser.urlbar.speculativeConnect.enabled" = false;
"browser.places.speculativeConnect.enabled" = false;
"browser.newtabpage.activity-stream.feeds.weatherfeed" = false;
"browser.newtabpage.activity-stream.showWeather" = false;
"browser.region.update.enabled" = false;
"browser.discovery.enabled" = false;
# visible, optional: policies.Permissions.Autoplay = { Default = "block-audio-video"; };
```

Fission itself stays on (site isolation). Low-memory unloading only acts when RAM runs short (typically during a game), and it frees whole tabs, which beats compressing them into zram.

qBittorrent, appended to the activation:

```bash
conf="$HOME/.config/qBittorrent/qBittorrent.conf"
if [ -f "$conf" ] && ! ${pkgs.procps}/bin/pgrep -x qbittorrent >/dev/null; then
  ini=${pkgs.crudini}/bin/crudini
  $DRY_RUN_CMD $ini --set "$conf" BitTorrent 'Session\RefreshInterval' 3000
  $DRY_RUN_CMD $ini --set "$conf" BitTorrent 'Session\LSDEnabled' false
  $DRY_RUN_CMD $ini --set "$conf" BitTorrent 'Session\DiskIOType' Posix
  $DRY_RUN_CMD $ini --set "$conf" Preferences 'Connection\ResolvePeerCountries' false
  $DRY_RUN_CMD $ini --set "$conf" SpeedWidget Enabled false
fi
```

Add the same keys to the seed file for fresh installs. Mind Nix `''` escaping of the backslashes, and confirm the Disk IO type in Tools → Options → Advanced afterwards.

### 2.8 Fonts and wallpapers

`fonts.enableDefaultPackages` adds unifont (28 MB), noto-cjk-serif (57 MB), freefont and gyre on top of Plasma's Noto. Every GUI process sorts the whole set for fallback.

```nix
# system/modules/desktop.nix
fonts.enableDefaultPackages = false;
fonts.packages = with pkgs; [ dejavu_fonts liberation_ttf noto-fonts-cjk-sans noto-fonts-color-emoji ];
```

`7.jpg` is 7680×2160 on a 5120×1440 screen, so plasmashell decodes 66 MB instead of 29 MB at each slideshow change. Scale it at build time, or replace the file:

```nix
# home/programs/desktop/plasma/workspace.nix
wallpaperSlideShow.path = pkgs.runCommand "wallpapers" { nativeBuildInputs = [ pkgs.imagemagick ]; } ''
  mkdir $out
  for f in ${./files/Wallpapers}/*; do
    magick "$f" -resize '5120x1440^' -gravity center -extent 5120x1440 -quality 92 "$out/$(basename "''${f%.*}").jpg"
  done
'';
```

- **Fonts:** 1–5 MB per GUI process. Rare scripts that only unifont covered become boxes.
- **Wallpaper:** a 30–60 MB lower peak at each change. Lossy re-encode.

### 2.9 Logs

```nix
services.journald.settings.Journal = {   # merges with the existing Audit = "keep"
  SystemMaxUse = "256M";
  SystemMaxFileSize = "32M";
  MaxRetentionSec = "1month";
};
```

- **Saves:** 10–40 MB of mapped journal in journald, and faster `journalctl`. `services.journald.extraConfig` no longer exists in this nixpkgs.

### 2.10 Boot path

```nix
# system/modules/network.nix
networking.nftables.enable = true;     # one atomic `nft -f` instead of ~50 iptables calls on the sysinit path

# system/modules/boot.nix
boot.bcache.enable = false;            # probe-bcache runs for every block device, in the initrd and after
boot.loader.timeout = 1;               # 5 s by default; hold a key for the menu
```

Only after `lsblk -o NAME,TYPE,FSTYPE` on the machine shows no LVM, LUKS or dm devices (the evaluation used a stub `hardware-configuration.nix`):

```nix
services.lvm.enable = false;           # dm/lvm udev rules on every block event, smaller initrd
systemd.shutdownRamfs.enable = false;  # no copy of systemd-shutdown into /run/initramfs at each shutdown
```

- **Saves:** 0.3–1 s of CPU per boot, 4 s of menu wait, and 0.1–0.5 s per shutdown.

### 2.11 Fold system-tuning into `boot.kernel.sysctl`

Every value in `system-tuning/script.sh` is static, and `is_laptop` can be `helpers.isLaptop` at build time. The service starts bash and sysctl at every boot and switch, and waits for (and pulls in) NetworkManager for no sysctl reason. `systemd-sysctl` applies the same keys early in boot, and to network interfaces as they appear. Keys that NixOS also sets need `lib.mkForce`:

- `kernel.kptr_restrict`
- `vm.max_map_count`
- `net.core.{r,w}mem_max`
- the `disable_ipv6` pair, or use `networking.enableIPv6 = false` instead
- `kernel.core_pattern`, see 2.3

Redundant lines to drop:

- `ksm/run=0`: the kernel default, and `hardware.ksm` is off.
- `kernel.watchdog` and `kernel.nmi_watchdog`: already on the kernel command line.
- `fs.inotify.max_user_watches`: NixOS already sets 524288.

Leave `kernel.timer_migration` at the kernel default (1) on the desktop too. The script's comment says 0 stops timers from waking idle cores; it is the other way round. With 1, idle cores hand their global timers to a core that is awake, so they stay in deep idle. With 0, every idle core wakes for its own timers. During games `gameboost-pmqos` keeps cores in C1 anyway.

- **Saves:** 20–40 ms per boot and switch, a unit, and an ordering edge. Tens to hundreds of idle-core wakeups per second outside games, from `timer_migration`.

### 2.12 Smaller items

| Change | Where | Gain | Note |
|---|---|---|---|
| `MALLOC_ARENA_MAX=2` for plasmashell, kded6 and lactd | `systemd.user.services.plasma-plasmashell = { overrideStrategy = "asDropin"; enableDefaultPath = false; environment.MALLOC_ARENA_MAX = "2"; };` (same for `plasma-kded6`); `systemd.services.lactd.environment.MALLOC_ARENA_MAX = "2";` | 25–80 MB of fragmented glibc arenas | Plasma's user units come from `share/systemd/user`. Without `asDropin`, NixOS writes a full unit that shadows the real one. Never for KWin, PipeWire or games. |
| `nix.daemonCPUSchedPolicy = "batch"; nix.daemonIOSchedClass = "idle";` | `system/configuration.nix` | Your own `nix build`/`nix shell` builds stop competing with the game and desktop | Root jobs already run in `background.slice` |
| `systemd.slices.background.sliceConfig.MemoryHigh = "25%";` | `system/configuration.nix` | Upgrades, GC and optimise reclaim their own page cache first instead of evicting the desktop's and Steam's | Throttles, never kills. `IOSchedulingClass=idle` does nothing on NVMe with the `none` scheduler, so this is the only effective cache protection. |
| `services.upower.noPollBatteries = lib.mkIf (!helpers.isLaptop) true;` | `desktop.nix` (add `helpers`) | Periodic peripheral battery refresh | HID batteries report by uevent |
| `networking.networkmanager.unmanaged = lib.mkIf (!helpers.isLaptop) [ "type:wifi" ];` | `network.nix` | wpa_supplicant never starts, no scans | Only if the desktop has a Wi-Fi chip (`nmcli device`) |
| `kactivitymanagerdrc.Plugins."org.kde.ActivityManager.ResourceScoringEnabled" = false;` | `config.nix` | Stops processing every resource event that `what-to-remember=2` throws away | Key name from upstream; check after switching |
| udev hdparm rule: `ACTION=="add"` instead of `"add|change"` | `udev.nix` | A few forks per trigger | |
| GameBoost patterns built in Nix and validated in the derivation; ExecStart runs `gameboostd` directly | `gameboost/default.nix` | One bash and one `gameboostd -n` per boot | A bad pattern then fails the build, not the service |
| nix-daemon idle stop: an hourly timer stops `nix-daemon.service` when its cgroup holds only the listener | `configuration.nix` | 10–30 MB after a nix command was used | The socket restarts it on the next use. Rarely needed once 1.4 is in. |

## Phase 3: GameBoost does more, only while a game runs

All of these reuse GameBoost's existing start/exit hooks, state files under `/run/gameboost` and the restore path, so they apply and undo by themselves, including after a GameBoost crash (`ExecStopPost`).

### 3.1 Freeze maintenance that is already running

The maintenance gate only blocks *new* runs. An upgrade, GC, optimise, fstrim or fwupd refresh already in progress keeps taking idle cores, memory bandwidth and I/O beside the game (`CPUWeight=idle` doesn't stop that). Freeze them with the cgroup freezer, and thaw at game exit:

```bash
# start.sh
FROZEN=/run/gameboost/frozen
FREEZE_UNITS=(nixos-upgrade.service nix-gc.service nix-optimise.service fstrim.service fwupd-refresh.service)
freeze_maintenance() {
    local unit active=()
    for unit in "${FREEZE_UNITS[@]}"; do
        case $(systemctl is-active "$unit" 2>/dev/null) in active | activating | reloading) active+=("$unit") ;; esac
    done
    ((${#active[@]})) || return 0
    printf '%s\n' "${active[@]}" >> "$FROZEN"
    systemctl freeze "${active[@]}" 2>/dev/null
}

# exit.sh, before start_cups / resume_deferred_upgrade
thaw_maintenance() {
    local units=()
    [ -f "$FROZEN" ] || return 0
    mapfile -t units < "$FROZEN"; rm -f "$FROZEN"
    ((${#units[@]})) && systemctl thaw "${units[@]}" 2>/dev/null
}
```

- **Saves:** rarely anything, but a lot when it does: several cores for minutes when a game overlaps an upgrade.
- **Loses:**
  - A frozen download can time out; nixos-upgrade then retries in 1 h (`Restart=on-failure`).
  - A frozen GC holds Nix's GC lock, so a manual `nix build` during the game waits.

### 3.2 Background apps at the lowest CPU weight

`start.sh` already raises the game's cgroups to `cpu.weight` 1000 through `set_saved`. `exit.sh` already restores every saved `*cpu.weight*`. Writing 1 to the qBittorrent and Thunderbird scopes uses the same path (after `boost_tree`, so the game's own cgroups in `CG_DONE` are never lowered):

```bash
deprioritize_background() {
    local c name pid cg line
    for c in /proc/[0-9]*/comm; do
        IFS= read -r name < "$c" || continue
        case $name in qbittorrent | thunderbird) ;; *) continue ;; esac
        pid=${c#/proc/}; pid=${pid%/comm}; cg=
        while IFS= read -r line; do [[ $line == 0::* ]] && { cg=${line#0::}; break; }; done < "/proc/$pid/cgroup"
        [ -n "$cg" ] && [ -z "${CG_DONE[$cg]+x}" ] || continue
        CG_DONE[$cg]=1
        set_saved "/sys/fs/cgroup$cg/cpu.weight" 1
    done 2>/dev/null
}
```

- **Effect:** total CPU stays the same, but qBittorrent hashing and Thunderbird syncs run behind the game when they compete.
- **Excluded:** Discord, because of voice.

### 3.3 Stop idle on-demand KDE helpers at game start (optional)

`plasma-ksystemstats` and `plasma-kscreen-osd` are D-Bus activated and never exit; ksystemstats stays after the system monitor is closed. Stopping them at game start (if the system monitor isn't open) frees 30–70 MB, and D-Bus starts them again on next use. Never `plasma-dolphin` or `kio-fuse`: they hold windows and mounts.

## Phase 4: kernel and systemd manager

```nix
# system/modules/boot.nix
systemd.settings.Manager.DefaultIPAccounting = false;   # nixpkgs sets it true with mkDefault
boot.kernelParams = [
  "kfence.sample_interval=0"    # no 2 MiB KFENCE pool, no 10/s sampling timer
  "audit=0"                     # nothing uses audit; makes it definitive
];
boot.kernel.sysctl."vm.watermark_boost_factor" = 0;   # with zram: no reclaim bursts after fragmentation events
```

Also in Phase 4:

- **Under memory pressure, give back huge pages that are mostly empty.** The CachyOS kernel uses THP=always with `max_ptes_none=511`. With that setting, khugepaged collapses 2 MiB regions that are almost entirely empty, and the underused-THP shrinker never splits anything. Set it to 409, and `max_ptes_swap` to 0 so khugepaged doesn't decompress pages from zram just to build a huge page. Write the values with a oneshot that has `ExecStop` writing 511/64, like `mglru-min-ttl`, so turning it off restores the defaults. **Saves:** tens to a few hundred MB under memory pressure.
- **IP accounting:** turning it off removes two BPF programs per unit (ingress and egress) that run on every packet for each cgroup level. That is about 1–3% of a core during a 1 Gbit/s Steam download, plus 1–2 MB.
- **Blacklist** `sp5100_tco` (the AMD chipset watchdog; `iTCO_wdt` is already blacklisted). Also blacklist `btusb` and `bluetooth` while `hardware.bluetooth.enable` is false. Blacklist `kvm_amd` and `kvm` only if no VMs or emulators are used. Check `lsmod` first; unloaded modules cost nothing.

Two more boot parameters remove per-event accounting. Each has an interaction:

| Parameter | Removes | Interaction |
|---|---|---|
| `cgroup_disable=pressure` | Per-cgroup PSI updates on every context switch, for every ancestor cgroup (app scopes are 5–7 levels deep). About 0.3–1.5% of a core at gaming switch rates. `/proc/pressure` stays. | systemd-oomd is off and nothing in the repo reads `*.pressure`. But systemd's `MemoryPressureWatch=` (journald, logind, the user manager and others trim caches on memory pressure) loses its signal and stays quiet. |
| `cgroup.memory=nokmem,nosocket` | Charging every slab object and socket buffer to a cgroup. 5–30 MB of per-object pointers, plus CPU per allocation. | Dentries and inodes created by nix-optimise and GC are then no longer counted against `background.slice`'s `MemoryHigh` (2.12). Page cache still is. |

## Decisions for the user

These change something visible, or trade security or latency, so they are not part of the phases above.

| Option | Gain | Cost |
|---|---|---|
| **Steam on demand** (delete the autostart entry; any game shortcut, `steam://` link or the menu starts it) | 0.4–0.9 GB and Steam's background CPU whenever Steam isn't needed. The largest single item. | No presence, chat or background updates until opened; the first game launch waits 10–20 s. |
| **`threadIrqs` follows `xhciIrqPriority.enable`** (`default = config.latency.xhciIrqPriority.enable;` in latency.nix; update latency.md) | One thread wake-up and two context switches less per interrupt (8 kHz mouse = 8,000/s); 0.2–1% of a core | latency.md marks it "on (unchanged)". Measure as latency.md describes. |
| **Freeze Thunderbird during games** (GameBoost, `systemctl --user freeze app-thunderbird@autostart.service`, thaw at exit) | No CPU or wakeups during play | No mail notifications during play; clicking its tray icon hangs until the game ends. Never for Discord or Steam. |
| **Mask xembedsniproxy** (`systemd.user.services.plasma-xembedsniproxy.enable = false;`) | 10–15 MB, one Xwayland client | Wine/X11 tray icons vanish. First check `RegisteredStatusNotifierItems` on `org.kde.StatusNotifierWatcher` while the usual apps run. |
| **Proactive reclaim at game start**: write 25% of `memory.current` to each other app scope's `memory.reclaim`, at idle priority | Moves 0.4–1 GB of cold app memory into zram during loading instead of mid-game | Disputed: under pressure, MGLRU does the same by itself. First alt-tab back is slower. Only if mid-game reclaim stalls show up. |
| **zram algorithm** `zstd(level=1)` or `lz4` | 30–70% less CPU per swapped page | Less fits in the same RAM. Keep plain zstd unless `zramctl` shows heavy use during games. |
| **Discord flags** (`commandLineArgs = "--js-flags=--optimize-for-size --renderer-process-limit=1"`; `--disable-gpu`) | 30–80 MB; `--disable-gpu` another 80–200 MB | Slower JS. Without the GPU process, video and screen share run on the CPU. Discord may ignore flags; measure. |
| **Lactd headless build** (daemon from a `--no-default-features` build, GUI unchanged) | 5–15 MB | Local Rust build at every lact update (not cached) |
| `init_on_alloc=0`, `mitigations=off` | 0.5–3% and 2–10% of kernel time | Removes hardening against real attacks (browser JS, game code from the internet). Not recommended. |

## Settings only the apps can change

None of these can be set from Nix:

- **Steam:**
  - Settings → Interface → turn off GPU-accelerated web views (one CEF GPU process, 80–150 MB).
  - Library → Low Performance Mode.
  - Turn off Remote Play and Game Recording if unused.
  - Turn the overlay off per game where it isn't used (100–200 MB per game).
- **Discord:** Activity Privacy → stop sharing detected activities (stops the periodic process-list scan); Accessibility → reduced motion, no GIF autoplay, no animated emoji.
- **Firefox:** check `about:support` that VA-API video decoding is active.

## Check on the machine before applying

| Item | Check |
|---|---|
| kded list (2.1) | `qdbus org.kde.kded6 /kded org.kde.kded6.loadedModules` before and after |
| Tray (2.6) | `extraItems` in `~/.config/plasma-org.kde.plasma.desktop-appletsrc` |
| Autostarts (1.6) | `systemctl --user list-units 'app-*@autostart.service'` |
| LVM, shutdown ramfs (2.10) | `lsblk -o NAME,TYPE,FSTYPE` |
| xembedsniproxy | `busctl --user get-property org.kde.StatusNotifierWatcher /StatusNotifierWatcher org.kde.StatusNotifierWatcher RegisteredStatusNotifierItems` |
| Wi-Fi chip | `nmcli device` |
| Modules (Phase 4) | `lsmod \| grep -E 'sp5100\|kvm\|btusb'` |
| THP | `cat /sys/kernel/mm/transparent_hugepage/{enabled,khugepaged/max_ptes_none}` |
| zram use in games | `zramctl` during play |

## Measuring

Compare before and after on the same kind of session (fresh login, apps settled for 5 minutes, then the same game):

| Measures | Tool |
|---|---|
| RAM per unit and app | `systemd-cgtop -m`, `systemctl --user status`, `smem -tk -c "pid name pss"` (`nixpkgs#smem`) |
| Idle CPU and wakeups | `powertop` (Overview: events/s per process), `pidstat -u 60 1` (`nixpkgs#sysstat`) |
| Boot and login | `systemd-analyze critical-chain plasmalogin.service`, `systemd-analyze blame`, `systemd-analyze --user blame` |
| What is resident | `systemctl --user list-units --state=running`, `busctl --user list --activatable` |
| Memory pressure | `cat /proc/pressure/memory`, `zramctl` |
| Context switches | `perf stat -e context-switches,cpu-migrations -a sleep 10` during a game |

Undo: `sudo nixos-rebuild switch --rollback`, or pick an older generation in the boot menu. Kernel parameters and module blacklists change at the next boot. Everything else applies and undoes on switch.

## Considered and left out

| Idea | Why not |
|---|---|
| Firefox Fission off | The largest Firefox RAM win, but it removes site isolation (Spectre-class protection). |
| Replacing Discord with OpenAsar/Vencord, or Steam with another client | Replaces applications. |
| Discord on native Wayland (`NIXOS_OZONE_WL`) | `XwaylandEavesdropsMouse` suggests X11 push-to-talk on mouse buttons, which native Wayland would break. |
| Stopping lactd after applying | It resets the GPU when it exits and re-applies after resume. |
| `rtkit --no-canary` | 0.2 wakeups/s for losing the runaway-RT-thread watchdog. |
| `TimerSlackNSec` on idle daemons | No measurable CPU change. |
| KSM | A few percent at best on Electron/CEF; ksmd wakes about 50/s while scanning. |
| Global `MALLOC_ARENA_MAX`/`GLIBC_TUNABLES` | Games, Wine and Mesa shader threads would inherit it. Firefox, Thunderbird and Electron don't use glibc malloc anyway. |
| Shrinking zram (`memoryPercent = 25`) or growing it (100) | Neither cuts overhead: the always-resident table is 0.2% of RAM at 50%. Size is an OOM-headroom choice. |
| Removing the udevadm settle before the greeter | Possible black screen if amdgpu probes late. Measure with `systemd-analyze critical-chain` before considering it. |
| Trimming the initrd (`includeDefaultModules = false`) | Saves 0.1–0.5 s; an unbootable generation if a root driver is missing. |
| Lazy RCU, `nohz_full`, `tsc=reliable` | Extra kthreads, latency risk, or negligible. |
| HM as a user service at login | Would run plasma-manager rewrites in parallel with Plasma startup at every login. |
| Safe Browsing off | Loses malware protection. |

## Rough total

Phases 1 and 2, without the user decisions:

- **RAM:** about 300–500 MB less resident at idle (cupsd, colord, the GTK portal, kwrited, kded modules, tray applets, KWin effects, WirePlumber, speech-dispatcher, Tidal's server, the Firefox spares and arenas). fwupd's 30–80 MB for 2 h a day and nix-daemon's 10–30 MB are gone too.
- **Boot:** a few seconds shorter, and 2–5 s less CPU per boot and login.
- **Idle CPU:** a few hundred fewer wakeups per second.
- **Steam on demand:** another 0.4–0.9 GB.

All of these are estimates until measured as above.
