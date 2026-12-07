# CPU and RAM plan

A plan for cutting the CPU time and RAM that this config spends on things nobody is using. It is now implemented; see [Status](#status) for what differs from the text below and what still needs a check on the machine. A second pass, [Round 2](#round-2), covers areas the first one didn't. The rules it follows:

- No application is replaced. Each one is trimmed to what it is used for here.
- Anything that has to exist but is only needed now and then starts on demand (socket, D-Bus, path or timer activation, or a GameBoost hook) and stops again on its own. Nothing needs a manual step.
- Nothing in [latency.md](latency.md) gets worse. The one latency switch that changes (`threadIrqs`, Phase 4) follows `xhciIrqPriority`, as decided, and latency.md's table changes with it.
- Nothing is compiled from source. Items that would need a local build are listed under [Later](#later-needs-building-from-source).

Versions checked (flake.lock of 2026-11): nixpkgs 27.05pre1133370, kernel 7.3 (CachyOS), systemd 262, Plasma 6.8.3, KDE Frameworks 6.32, KDE Gear 26.08.3, PipeWire 1.6.11, WirePlumber 0.5.19, NetworkManager 1.58.1, fwupd 2.1.10, CUPS 2.4.20.

How it was checked:

- **Evaluation:** the real flake was evaluated read-only, with the private `nixos-x86-64-v3-repo` input replaced by a stub (it could not be fetched). Every Nix snippet below was applied to a copy of the repo and evaluated together with the others. Snippets that failed evaluation in the first draft were fixed and evaluated again.
- **Package contents:** unit files, default configs, kded plugin metadata, autostart entries and binaries were read from cache.nixos.org without building anything. Upstream sources were read at the locked revisions.
- **Review:** each claim was then checked by independent reviewers who tried to refute it, and a final pass looked for anything the plan missed.

There was no live machine, so **every MB and CPU figure is an estimate**. The stub also hides the CachyOS kernel config and the private Look override, so anything that depends on them says to check the machine first.

## Status

Implemented, except as listed here. The code is authoritative where it differs from a snippet below.

The final review of the implementation changed or dropped these items:

- **1.2 (GTK portal) is not applied.** GTK4 host apps (the LACT GUI, ProtonPlus) read GTK settings only through the Settings portal, and those outrank `settings.ini`. Moved to "Considered and left out".
- **`MALLOC_ARENA_MAX` is set for lactd only (2.12).** plasmashell and kded6 pass their environment to every app they launch, games included.
- **Desktop Wi-Fi stays managed (2.12).** `unmanaged = [ "type:wifi" ]` would leave a desktop that uses Wi-Fi offline. Apply it only after `nmcli device` shows no Wi-Fi device.
- **The battery applet stays in the tray on desktops (2.6).** It was there before, and it also holds the power-profile switcher and peripheral batteries.
- **`background.slice` uses `MemoryHigh = "4G"`, not 25% (2.12).** A percentage would throttle an evaluation on small-RAM machines.
- **Zed:** settings are merged by a Home Manager activation step that uses the cached json5 package, instead of `programs.zed-editor`, whose json5 reader isn't cached (no local build). A `settings.json` that doesn't parse is left alone with a warning.
- **Firefox:** `browser.discovery.enabled` is not set; it belongs to the Add-ons Manager, which stays untouched.
- **Empty boot one-shots:** `post-boot`, `linger-users` and `network-local-commands` are disabled only while they have nothing to do, so they come back if their inputs are ever set.
- **GameBoost (3.3, 3.4):**
  - The reclaim write has no fallback, since kernel 7.3 accepts `swappiness=`.
  - `trim_desktop` and `restore_desktop` share a lock, so an early game exit can't leave an effect unloaded.
  - Every session-bus call has a 2 s timeout.

Not implemented on purpose:

- GameBoost patterns built in Nix: saves one short bash process per boot, and would mean restructuring game detection.
- LVM, the shutdown ramfs and the kvm blacklist: they wait for the checks on the machine listed below.

Evaluated with the real flake, including the v3 repo. These were built: the GameBoost package, the upgrade gate (shellcheck) and the wallpapers. The GameBoost hooks, the trim/restore race and the Zed merge were exercised with stubs. Still to see on the machine: everything under [Check on the machine](#check-on-the-machine-before-applying) and [Measuring](#measuring).

## Where it goes today

Rough idle footprint after login, largest first:

| What | RAM (est.) | Started by | Note |
|---|---|---|---|
| Steam client + steamwebhelper | 0.6–1.2 GB | login autostart | Games run in Steam's cgroup. Stays at login (decided). |
| Firefox | 0.6–2.5 GB | on demand | Keeps 3 spare content processes and a preloaded new tab. |
| Discord | 0.5–1 GB | login autostart | Can spawn a speech-dispatcher daemon. |
| Thunderbird | 0.25–0.5 GB | login autostart | Gloda indexes every message in the background. |
| plasmashell, KWin, Xwayland | 0.45–0.8 GB | session | The tray auto-adds default applets that plasma-manager never lists. |
| kded6 and its modules | 60–110 MB | session | About 25 modules autoload; about ten have nothing to do here. |
| Other Plasma helpers | 250–400 MB | session | Includes xembedsniproxy, the GTK portal, and the Flatpak document portal. |
| cupsd + colord | 20–30 MB | **all session** | cupsd can't idle-exit while its web interface is on (the nixpkgs default); cupsd wakes colord. |
| fwupd | 30–80 MB | ~5 min every day | The daily refresh wakes it, then it exits after its 300 s idle timeout. |
| nix-daemon | 10–30 MB | **every boot** | Home Manager activation at boot starts it, and it never exits. |

CPU at idle is low already: gameboostd is event-driven, and the maintenance timers are age- and game-gated. The CPU left to win is in four places:

- **Every boot and login:** a full Home Manager activation on the greeter's critical path. Because that activation deletes plasma-manager's run-once stamps, every login then re-applies the look-and-feel and rebuilds the panel. There are also a splash, DrKonqi's journal scan, the Steam config patcher, and several one-shots that do nothing.
- **Per event:** per-packet cgroup IP accounting, a shell script on every NetworkManager event, KWin's shake-cursor check on every mouse movement, and an IRQ thread wake-up per interrupt.
- **Background apps:** Tidal's 500 ms poll with throttling disabled, Thunderbird's indexer, and Firefox's speculative connections.
- **Maintenance:** the daily auto-upgrade re-evaluates the whole system even when `flake.lock` did not change.

Already done, so not proposed again:

- event-driven gameboostd;
- age- and game-gated maintenance in `background.slice`;
- CUPS socket activation;
- wpa_supplicant and accounts-daemon on D-Bus;
- ModemManager, geoclue, orca, speechd and systemd-oomd off;
- KRunner, Discover and others excluded;
- the kunifiedpush, gmenudbusmenuproxy and kaccess masks;
- Baloo indexing off;
- kactivitymanagerd's scoring plugin told to remember nothing (`what-to-remember = 2`);
- ksycoca rebuilt only on change;
- man cache built at build time;
- watchdogs off;
- KSM off;
- MGLRU min_ttl;
- zswap off in front of zram.

## Phase 1: on demand instead of always on (nothing visible changes)

### 1.1 cupsd and colord only while printing

cups.socket starts `cupsd -l` on demand. Under systemd, cupsd only exits when idle if `WebInterface` is off (`main.c`: the idle exit requires `!WebInterface`), and nixpkgs defaults `services.printing.webInterface = true`. So the first client that connects, usually Plasma's print-manager at login, starts a cupsd that then stays for the session. print-manager also renews a CUPS D-Bus subscription every hour, which would restart cupsd even after an idle exit. cupsd in turn wakes colord, which never exits. That is why GameBoost's `start.sh` has to stop CUPS for games.

```nix
# modules/desktops/common/system.nix, next to printing.enable
printing.webInterface = false;   # lets socket-activated cupsd exit when idle

# modules/desktops/plasma/home/config.nix, kded5rc
Module-printmanager.autoload = false;     # no hourly subscription renewal

# modules/desktops/common/system.nix
# cupsd.nix turns colord on with mkDefault; KWin does display ICC itself, and
# colord-kde's kded module is X11-only.
services.colord.enable = false;
```

This item depends on 2.6: the print-manager tray applet also connects to CUPS, and `knownItems` there keeps Plasma from auto-adding it.

- **Saves:** about 20–30 MB for the whole session. cupsd starts for a print dialog or `lp` and exits about a minute after it goes idle. `stop_cups` in GameBoost still stops cups.socket at each game start, so print jobs still wait until the game ends. Keep it as is.
- **Loses:**
  - `http://localhost:631`.
  - Plasma pop-ups for low ink/toner, new printers and job progress.
  - colord printer profiles.
  - Printing, queues and the Printers settings page keep working.

### 1.2 No GTK portal in Plasma (not applied, see Status)

plasma-workspace's `kde-portals.conf` says `Settings=kde;gtk;`, so xdg-desktop-portal starts the GTK backend (GTK3 + dconf) and keeps it for the session. A system copy in `/etc/xdg` wins:

```nix
# modules/desktops/plasma/system.nix
xdg.portal.config.kde = {
  default = "kde";
  "org.freedesktop.impl.portal.Settings" = "kde";
  "org.freedesktop.impl.portal.Secret" = "kwallet";
  "org.freedesktop.impl.portal.Notification" = "plasmanotify";
};
```

Evaluated: the generated file matches upstream except for `Settings=kde`. xdg-desktop-portal-gtk stays installed; it is just no longer selected for Settings.

- **Saves:** about 20–35 MB.
- **Loses:** only sandboxed GTK apps lose the `org.gnome.*` keys, and no Flatpaks are installed. Host GTK apps read the `settings.ini` that kde-gtk-config writes. A GTK4 app that reads settings only through the portal may miss a GNOME-specific key; check one GTK4 app if any are used.

### 1.3 fwupd: fewer daemon starts

`fwupd-refresh` starts the daemon once a day. The daemon loads every plugin and probes every device, then exits after `IdleTimeout`, which defaults to 300 s (`fu-engine.c`). This is a small item: the main gain is starting it weekly instead of daily, as decided.

```nix
# modules/services/maintenance.nix, inside the mkIf
services.fwupd.daemonSettings = {
  IdleTimeout = 120;
  DisabledPlugins = [ "modem_manager" ];   # ModemManager is off
};
```

In `modules/services/maintenance.nix`, change the existing line (don't add a second one; two definitions conflict):

```nix
(lib.mkIf config.services.fwupd.enable (gated "fwupd-refresh" week))
```

Also update the comment in `maintenance.nix` that says metadata is downloaded daily.

- **Saves:** 6 of 7 daemon starts (plugin load, device probe, 30–80 MB for a few minutes each), and the modem plugin on the rest.
- **Loses:** new firmware metadata shows up up to a week later. A second `fwupdmgr` command more than 2 minutes after the first re-probes devices (a few seconds).

### 1.4 Home Manager activation at boot only when the generation changed

`home-manager-henrik.service` runs the full activation at every boot. That means:

- `sh -el`, link checks, and the gcroot through nix-daemon;
- plasma-manager rewriting about 40 KDE rc files;
- the Tidal, Faugus and qBittorrent snippets.

The unit is ordered `Before=systemd-user-sessions.service`, so it delays the greeter, and it is why nix-daemon is resident all session.

It also costs a second time at login. With `overrideConfig = true`, every activation deletes plasma-manager's `~/.local/share/plasma-manager/last_run_*` stamps. So at every login, `run_all.sh` (plasma-manager's autostart entry) treats all run-once scripts as new and runs them again:

- `plasma-apply-lookandfeel -a` and `plasma-apply-colorscheme`. Each broadcasts a theme or palette change to KWin, plasmashell and every running KDE app.
- The panels script. It deletes `plasma-org.kde.plasma.desktop-appletsrc`, then plasmashell tears down the panel it just built and builds it again: Kickoff, the task manager, the tray with all its applets, and the clock.
- The wallpaper slideshow script.

All of this lands while Steam, Discord and Thunderbird start.

Home files are persistent symlinks, so a plain reboot changes nothing that needs an activation. HM's own gcroot records which generation is active:

```nix
# modules/system/users.nix (add config and pkgs to the arguments)
systemd.services."home-manager-${username}".serviceConfig.ExecCondition =
  let gen = config.home-manager.users.${username}.home.activationPackage; in
  "${pkgs.writeShellScript "hm-generation-changed" ''
    [ "$(readlink -f "''${XDG_STATE_HOME:-$HOME/.local/state}/home-manager/gcroots/current-home" 2>/dev/null)" != ${gen} ]
  ''}";
```

The unit has `User=henrik`, so systemd sets `HOME`. If it were unset, the test is "not equal" and the activation runs, which is the safe side.

- **Still runs automatically:**
  - On `nixos-rebuild switch`. switch-to-configuration starts `multi-user.target` again, which starts the (inactive) unit, and the condition passes because the generation differs. When the generation didn't change, the condition skips it at no cost.
  - On the first boot after the auto-upgrade's `nixos-rebuild boot`, and on booting a different generation, because the gcroot differs.
  - After a half-finished activation, because HM writes the gcroot last.
- **Saves:**
  - About 1–3 s of CPU per boot, off the greeter's critical path.
  - nix-daemon's 10–30 MB until something actually uses nix.
  - At every login after a plain reboot, the look-and-feel apply, the panel rebuild and the wallpaper script: roughly 1–4 s more CPU (unmeasured).
- **Loses / caveats:**
  - Settings changed in the GUI, and managed files deleted by hand, are put back at the next generation change instead of at the next boot.
  - The mutable-file steps (qBittorrent's crudini, the Tidal and Faugus jq filters, plasma-manager's rc rewrites) also run only on a generation change. A qBittorrent step skipped because qBittorrent was running waits for the next generation change, not the next boot.
  - On a boot where it was skipped, `systemctl status home-manager-henrik` shows `inactive` with `Result=exec-condition`. That is normal.
  - 2.3's splash setting needs its extra startup script once this is in (see 2.3).

Don't get the login saving by keeping `last_run_*` across activations instead. overrideConfig still strips the kdeglobals colour entries that plasma-manager doesn't mark persistent (`[Colors:Header]`, `[Colors:Complementary]`, and `ForegroundPositive` everywhere), and the `apply_themes` re-run is what puts them back.

### 1.5 Steam config patcher only when its config changed

*Superseded by [R2.5](#r25-steam-default-proton-without-steam-config-nix): the patcher and its flake input are gone.*

The patcher runs Python at every login. Stamp a hash of the config after a run that really patched:

```nix
# modules/bundles/gaming/home/steam.nix (add config and lib to the arguments)
systemd.user.services.steam-config-patcher.Service = let
  id = builtins.hashString "sha256" (builtins.toJSON config.programs.steam.config);
  stamp = "%S/steam-config-patcher.stamp";
in {
  Type = lib.mkForce "oneshot";   # ExecStartPost then runs only after the patcher exited 0
  ExecCondition = "${pkgs.runtimeShell} -c '[ \"$(cat ${stamp} 2>/dev/null)\" != ${id} ]'";
  ExecStartPost = "${pkgs.runtimeShell} -c 'if [ -d %h/.local/share/Steam/config ] && ! ${pkgs.procps}/bin/pgrep -u %U -x steam >/dev/null; then echo ${id} > ${stamp}; fi'";
};
```

Why each part is there:

- **`Type = oneshot`:** steam-config-nix uses `Type=exec`, where `ExecStartPost` runs as soon as the process starts. That would stamp before the patch is done, or even if it fails.
- **The `pgrep`:** the patcher exits 0 without patching when Steam is running.
- **The `-d` test:** the patcher also exits 0 without patching when there is no Steam install yet.

Neither of those two cases leaves a stamp. Hashing the unit's own `ExecStart` instead recurses.

- **Saves:** about 0.2–1 s of CPU and a 30–40 MB transient process per login.
- **Loses:** if Steam itself reverts a patched value, it is not put back until the config changes. Delete the stamp to force a run. HM activation now waits for the patcher to finish (it can wait for a running game before writing).

### 1.6 Login and boot one-shots that do nothing here

| Unit | Why it does nothing | Change |
|---|---|---|
| `xdg-document-portal` (resident) | A FUSE daemon that exposes host files to Flatpak/Snap apps. xdg-desktop-portal starts it through D-Bus at startup, and it never exits. No sandboxed apps are installed. | `systemd.user.services.xdg-document-portal.enable = false;` |
| fallback session restore | The session starts empty (`startWithEmptySession`). | Hide the autostart entry. |
| `plasma-restoresession.service` | Runs `qdbus … restoreSession` at each login; ksmserver returns at once when the session starts empty (`emptySession`). | `systemd.user.services.plasma-restoresession = lib.mkIf <every user has emptySession> { enable = false; };` |
| `xdg-user-dirs` | The folders already exist. | Hide the autostart entry. |
| `kde-baloo.service` | Indexing is off; it only runs its `ExecCondition`. | `systemd.user.services.kde-baloo.enable = false;` |
| `plasma-startupsound` | A Qt process for a login sound. | `systemd.user.services.plasma-startupsound.enable = false;` |
| `NetworkManager-dispatcher` at boot | It is D-Bus activated anyway. | `systemd.services.NetworkManager-dispatcher.wantedBy = lib.mkForce [ ];` |
| `post-boot`, `linger-users` | Empty scripts (no power-up commands, no lingering users). | `systemd.services.<name>.enable = false;` |
| `network-local-commands` | Only registers an empty static resolvconf record, because `networking.nameservers` is empty. | `systemd.services.network-local-commands.enable = lib.mkForce false;`. Keep it only while `networking.nameservers`, `search` and `domain` stay empty. |

The user-unit masks go into the existing `systemd.user.services` block in `modules/desktops/plasma/system.nix`, next to kunifiedpush-distributor, plasma-gmenudbusmenuproxy and plasma-kaccess:

```nix
# Document portal: exposes host files to Flatpak/Snap apps (and FileTransfer
# for dragging into them). None are installed; xdg-desktop-portal only logs
# "Document portal fuse mount point unknown" once at start and carries on.
# xdg-permission-store stays.
xdg-document-portal.enable = false;
kde-baloo.enable = false;
plasma-startupsound.enable = false;
```

The autostart entries use the same `Hidden=true` override pattern as `look.desktop`:

```nix
# modules/desktops/common/home/autostart.nix, xdg.configFile
"autostart/org.kde.plasma-fallback-session-restore.desktop".text = "[Desktop Entry]\nType=Application\nName=Plasma Session Restore\nHidden=true\n";
"autostart/xdg-user-dirs.desktop".text = "[Desktop Entry]\nType=Application\nName=User folders update\nHidden=true\n";
```

- **Saves:** the document portal (about 1–3 MB unique, 3–6 MB RSS, one FUSE mount and its threads), plus 6–8 short-lived processes per login (one of them the no-op session-restore call).
- **Loses:**
  - Deleted XDG folders are not recreated.
  - Baloo can't be turned back on from System Settings without removing the mask.
  - Dolphin and GTK4 apps no longer offer the portal format when dragging files. They still offer `text/uri-list`, which every host app uses.

kwrited is not in this list. Its autostart entry is `Type=Service`, which systemd's autostart generator skips under Plasma's systemd startup, so it never runs here.

### 1.7 DNS without a dispatcher script

`insertNameservers` installs `dispatcher.d/02overridedns`, which runs a sh, sed and grep chain on every NetworkManager event (link up and down, DHCP renewals). NetworkManager already writes through openresolv (`rc-manager=resolvconf`), and openresolv can put the same servers first itself:

```nix
# modules/system/network.nix: delete the insertNameservers line, then add
networking.resolvconf.extraConfig = "name_servers='1.1.1.1 1.0.0.1'";
```

Cloudflare stays first, followed by the DHCP servers, as now. Check `/etc/resolv.conf` after switching.

### 1.8 Ethernet without the login script

The `connect-ethernet` user service brings up profiles that already have `autoconnect=yes`. NetworkManager does that by itself. After its 4 default retries fail, it only tries again after 5 minutes or when the cable is plugged in again. The script only helps inside that 5-minute gap, and `0` (retry without limit) removes the gap. Then remove `home/services/auto-connect-ethernet`:

```nix
# modules/system/network.nix
networking.networkmanager.settings.main."autoconnect-retries-default" = 0;   # 0 = no limit
```

- **Loses:** a profile that was disconnected by hand stays down until it is activated by hand. Test an unplug and replug once before deleting the script.

### 1.9 Auto-upgrade skips identical inputs

Upgrades stay daily (decided). But `main.sh` runs `nixos-rebuild boot` even when `flake.lock` did not change. That is a full NixOS and Home Manager evaluation (20–60 s of CPU, a 1.5–3 GB peak) for the same result. Compare against a copy saved after the last *successful* upgrade, so a failed build is still retried.

In `modules/services/auto-update/main.sh`, right after the successful `nix flake update` check and before the commit block (the commit block has early `exit 0` paths):

```bash
# ---------- Skip if nothing changed since the last successful upgrade ----------
if cmp -s "$flake/flake.lock" /var/lib/nixos-upgrade.lock; then
  echo "Inputs unchanged since the last upgrade; skipping."
  schedule_check $((EPOCHSECONDS + gate_min_age))
  exit 1
fi
```

In `default.nix`, add `pkgs.diffutils` to `upgradeGate`'s `runtimeInputs`. Then add this line inside the existing `postStart = ''…'';` string, after `${lib.getExe upgradeGate} schedule-next`:

```nix
cp ${flakeDir}/flake.lock /var/lib/nixos-upgrade.lock.tmp && mv /var/lib/nixos-upgrade.lock.tmp /var/lib/nixos-upgrade.lock
```

Evaluated: the gate still builds with shellcheck.

- **Loses:** local edits that were never rebuilt by hand are applied by the next upgrade that changes an input, not by the next daily run.

### 1.10 Steam only on AC on laptops

Steam stays at login (decided). Desktops are unaffected. On a laptop that logs in on battery, Steam's 0.5–0.9 GB is not started:

```nix
# modules/desktops/common/home/autostart.nix
xdg.configFile."systemd/user/app-steam@autostart.service.d/ac.conf".text = ''
  [Unit]
  ConditionACPower=true
'';
```

The condition is only checked at login. Plugging in later doesn't start Steam; open it from the menu.

## Phase 2: trim what always-running processes load

### 2.1 kded modules with nothing to do here

All of these autoload (checked from each plugin's embedded metadata), and none of their features are used:

```nix
# modules/desktops/plasma/home/config.nix, kded5rc (next to the existing ones)
Module-appmenu.autoload = false;                     # global menu: no widget, gmenudbusmenuproxy masked
Module-baloosearchmodule.autoload = false;           # Baloo is off
Module-screenreader.autoload = false;                # orca is off
Module-donationmessage.autoload = false;             # yearly donation pop-up
Module-smbwatcher.autoload = false;                  # no Samba
Module-remotenotifier.autoload = false;              # remote:/ folder watcher
Module-wpad_detector.autoload = false;               # proxy auto-detect lookups on network changes
Module-lookandfeelautoswitcher.autoload = false;     # fixed Breeze Dark
Module-plasma_accentcolor_service.autoload = false;  # accent colour from wallpaper
```

`freespacenotifier` stays loaded on the desktop. GameBoost unloads it during games (3.4). `geotimezoned` doesn't autoload, so it needs no line. 2.2 removes plasma-browser-integration, so delete the existing `Module-browserintegrationflatpakintegrator` line too, since that module is no longer installed.

- **Saves:** about 5–15 MB in kded6, one Xwayland client (appmenu), and DNS lookups on network changes.
- **Loses:** WPAD proxy auto-detection. Check afterwards with `qdbus org.kde.kded6 /kded org.kde.kded6.loadedModules`.

### 2.2 Packages Plasma adds that aren't used

```nix
# modules/desktops/plasma/system.nix, environment.plasma6.excludePackages
plasma-browser-integration   # Firefox has no native-messaging host for it; Firefox's own MPRIS stays
```

```nix
# modules/desktops/plasma/system.nix
services.desktopManager.plasma6.enableQt5Integration = false;   # no Qt5 apps installed
```

dolphin-plugins stays (decided).

- **Loses:** a future Qt5 app would look unthemed.

### 2.3 Login splash, DrKonqi and coredumps

The splash is a QML process that animates while Steam, Discord and Thunderbird start.

```nix
# modules/desktops/plasma/home/workspace.nix (add pkgs to the arguments)
programs.plasma.workspace.splashScreen = { engine = "none"; theme = "None"; };
# plasma-apply-lookandfeel -a (apply_themes, priority 1) writes the Breeze splash
# back into ksplashrc from breezedark's defaults. With 1.4, nothing resets it at
# boot, so undo it right after apply_themes.
programs.plasma.startup.startupScript."ksplash_none" = {
  priority = 8;
  text = ''
    ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file ksplashrc --group KSplash --key Engine none
    ${pkgs.kdePackages.kconfig}/bin/kwriteconfig6 --file ksplashrc --group KSplash --key Theme None
  '';
};

# modules/desktops/plasma/system.nix, in the existing systemd.user.services block
plasma-ksplash.enable = false;
```

plasma-manager prints a build-time warning that `lookAndFeel` together with `splashScreen` is not recommended. The startup script and the unit mask are what make it hold anyway, so the warning can be ignored.

`system-tuning` sets `kernel.core_pattern = "|/dev/null"`, so no crash ever produces a dump. Even so, the following are all armed:

- systemd-coredump's socket;
- DrKonqi's journal scan at every login;
- DrKonqi's Sentry path watch, which is resident (its hourly timer only arms when reports are pending);
- DrKonqi's cleanup, which runs at every login and weekly.

Turn it all off (decided):

```nix
# modules/desktops/plasma/system.nix
systemd.coredump.enable = false;
systemd.user.services.drkonqi-coredump-pickup.enable = false;
systemd.user.services.drkonqi-coredump-cleanup.enable = false;   # plasma-core.target wants it directly
systemd.user.sockets.drkonqi-coredump-launcher.enable = false;
systemd.user.paths.drkonqi-sentry-postman.enable = false;
systemd.user.timers.drkonqi-sentry-postman.enable = false;
systemd.user.timers.drkonqi-coredump-cleanup.enable = false;
```

With `coredump.enable = false`, NixOS sets `core_pattern` to `core` with mkDefault, so any plain definition wins. When system-tuning is folded into `boot.kernel.sysctl` (2.11), `"kernel.core_pattern" = "|/dev/null";` needs no mkForce.

- **Saves:**
  - Splash: 0.3–1.5 s of CPU and a 60–100 MB transient process per login.
  - DrKonqi units: a journal-scanning process and a cleanup process per login, and a resident path watch.
- **Loses:** crash reports and the "app crashed" dialog. That matches what already happens, since dumps already go to `/dev/null`.

### 2.4 Audio graph: monitors and modules for hardware that isn't there

WirePlumber's main profile loads several things that aren't needed:

- libcamera on top of V4L2: a camera manager, IPA modules, and a probe of media devices;
- the Bluetooth monitors, although Bluetooth is off;
- an ALSA MIDI bridge.

PipeWire also loads an X11 bell module and watches D-Bus for jackdbus.

```nix
# modules/system/audio.nix (add config and lib to the arguments)
services.pipewire.wireplumber.extraConfig."90-trim-monitors"."wireplumber.profiles".main =
  { "monitor.libcamera" = "disabled"; "monitor.alsa-midi" = "disabled"; }
  // lib.optionalAttrs (!config.hardware.bluetooth.enable) { "hardware.bluetooth" = "disabled"; };

services.pipewire.extraConfig.pipewire."90-trim"."context.properties" = {
  "module.x11.bell" = false;
  "module.jackdbus-detect" = false;
};
```

- **Saves:** 5–15 MB, a libcamera thread, one Xwayland client, and a startup probe at every login.
- **Loses:** ALSA MIDI devices no longer appear in PipeWire. X11 bells that PipeWire plays now are silenced.
- **Keeps:** USB webcams (they use V4L2). Turning Bluetooth on brings its monitor back automatically.
- **Doesn't touch:** quantum and latency.

### 2.5 KWin effects: during games only

As decided, the desktop keeps its animations, and GameBoost unloads the costly effects while a game runs. See 3.4. That includes `shakecursor`, which inspects every pointer-motion event: thousands per second with a 1–8 kHz mouse.

### 2.6 System tray

plasma-manager writes `extraItems` but never `knownItems`, so Plasma auto-adds every default applet it hasn't seen before. Possible extras include:

- the camera indicator (a PipeWire client);
- the print manager (a CUPS connection; see 1.1);
- the battery, brightness, weather and dwell-click applets.

Listing them as known keeps the tray exactly as declared. plasma-manager's typed `systemTray` module can't set `knownItems` at the locked revision, so replace it with the generic widget form, which writes the same keys:

```nix
# modules/desktops/plasma/home/panels.nix
{
  name = "org.kde.plasma.systemtray";
  config.General = {
    extraItems = [
      "org.kde.plasma.clipboard"          # today it is only there by auto-add; without it Klipper stops
      "org.kde.plasma.devicenotifier"
      "org.kde.plasma.mediacontroller"
      "org.kde.plasma.networkmanagement"
      "org.kde.plasma.notifications"
      "org.kde.plasma.volume"
      "org.kde.plasma.battery"            # also the power-profile switcher and peripheral batteries
    ];
    knownItems = [
      "org.kde.plasma.battery" "org.kde.plasma.brightness" "org.kde.plasma.cameraindicator"
      "org.kde.plasma.clipboard" "org.kde.plasma.devicenotifier" "org.kde.plasma.dwellclicker"
      "org.kde.plasma.keyboardindicator" "org.kde.plasma.keyboardlayout" "org.kde.kscreen"
      "org.kde.plasma.manage-inputmethod" "org.kde.plasma.mediacontroller" "org.kde.plasma.networkmanagement"
      "org.kde.plasma.notifications" "org.kde.plasma.printmanager" "org.kde.plasma.volume"
      "org.kde.plasma.weather" "org.kde.plasma.bluetooth"
    ];
  };
}
```

Compared with today:

- the Bluetooth entry is dropped. It does nothing, because bluedevil isn't installed.
- the hidden browser-integration entry is dropped, because 2.2 removes the package.

Task-manager hover previews stay (decided). They cost nothing while a fullscreen game runs.

- **Saves:** 10–40 MB in plasmashell, depending on what was auto-added. Check `extraItems` in `~/.config/plasma-org.kde.plasma.desktop-appletsrc` first.
- **Loses:** nothing that is declared today.

### 2.7 Apps

| App | Change | Saves | Loses |
|---|---|---|---|
| Discord | Overlay `discord = prev.discord.override { withTTS = false; };` (`useGlobalPkgs`, so the autostart entry and the menu both pick it up) | 10–30 MB: no speech-dispatcher daemon | `/tts` is not spoken |
| Tidal Hi-Fi | jq filter (decided): `.api = false \| .disableBackgroundThrottle = false \| .updateFrequency = 1000` | HTTP server (5–15 MB); half the 500 ms polling of its media-session controller; hidden-window timers throttled (playing audio is never throttled) | Local HTTP API (Stream Deck-style tools); MPRIS position updates every 1 s |
| Thunderbird | In `policies.Preferences` (`Status = "default"`), decided: `mailnews.database.global.indexer.enabled = false`, `mail.chat.enabled = false`, `mail.shell.checkDefaultClient = false`. Optional: the `DisableChat` policy. Delete the dead `programs.thunderbird.settings` block (no HM profiles are declared, so it is never written). | Indexing bursts after every mail batch, 20–80 MB, and the sqlite file stops growing | Global search; Quick Filter and folder search stay. Chat. |
| Firefox | `profiles.default.settings`, below | 70–150 MB idle, more with many tabs | See below |
| qBittorrent | Merge keys into the *existing* config with crudini, only while qBittorrent isn't running (below). The seed is copied with `cp -n`, so changes to it never arrive. | Fewer UI refresh timers, no LAN discovery multicast, no speed-graph sampling | Peer discovery on the LAN; the speed graph |
| Zed | A Home Manager activation step merges `telemetry = { diagnostics = false; metrics = false; }; disable_ai = true; git.inline_blame.enabled = false;` into the mutable settings.json (the same merge `programs.zed-editor.userSettings` does, with the cached json5 reader). | git blame once per opened file and again 2 s after each edit; per-keystroke prediction requests; telemetry | Inline blame (still available as a command), AI features |
| Steam | Autostart `Exec`: add `>/dev/null 2>&1` inside the `bash -c` quotes | journald writes for Steam's constant console output | Steam keeps its own logs in `~/.local/share/Steam/logs` |

Notes on the table:

- **Discord:** the overlay only changes the wrapper. Discord is unfree, so it is never on cache.nixos.org and is already assembled locally from Discord's binary tarball. No source is compiled. Discord needs no stdout redirect, because its nixpkgs wrapper already sends output to `/dev/null` when it isn't on a terminal.
- **Thunderbird:** once, with Thunderbird closed, delete `global-messages-db.sqlite` from the profile to get its 50–500 MB of disk back.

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
```

Firefox loses:

- **Tabs and pages:**
  - A tab for a new site opens 50–150 ms slower, because its process is started on demand.
  - New tabs paint a little later (no preloaded new tab).
  - Back and Forward beyond 2 pages reload the page instead of showing it instantly.
  - All tabs of one site share one process (`webIsolated = 1`), so a hung tab can freeze the other tabs of that site.
- **New-tab page:** the weather widget is gone.
- **Low memory:** tabs unloaded when RAM runs short reload on click.

Fission itself stays on (site isolation). Low-memory unloading only acts when RAM runs short (typically during a game), and it frees whole tabs, which beats compressing them into zram. Autoplay stays as it is (decided).

qBittorrent, appended to the activation:

```bash
conf="$HOME/.config/qBittorrent/qBittorrent.conf"
# The running process is the wrapper's .qbittorrent-wrapped (comm ".qbittorrent-wr"), so match the command line.
if [ -f "$conf" ] && ! ${pkgs.procps}/bin/pgrep -u "$(id -u)" -f '(^|/)\.?qbittorrent(-wrapped)?( |$)' >/dev/null; then
  $DRY_RUN_CMD ${pkgs.crudini}/bin/crudini \
    --set "$conf" BitTorrent 'Session\RefreshInterval' 3000 \
    --set "$conf" BitTorrent 'Session\LSDEnabled' false \
    --set "$conf" BitTorrent 'Session\DiskQueueSize' 67108864 \
    --set "$conf" SpeedWidget Enabled false
fi
```

One crudini run takes all the keys (each run is a Python start of about 45 ms). Inside `''…''`, backslashes are literal, so write them once. Add the same keys to the seed file for fresh installs. Optionally pass `--ini-options=nospace` so crudini keeps Qt's `key=value` style. The disk I/O type needs no line: libtorrent's default is already pread/pwrite. `ResolvePeerCountries` already defaults to off.

### 2.8 Fonts and wallpapers

`fonts.enableDefaultPackages` adds unifont (28 MB), noto-cjk-serif (57 MB), freefont and gyre on top of Plasma's Noto. Every GUI process sorts the whole set for fallback.

```nix
# modules/desktops/common/system.nix
fonts.enableDefaultPackages = false;
fonts.packages = with pkgs; [ dejavu_fonts liberation_ttf noto-fonts-cjk-sans noto-fonts-color-emoji ];
```

`7.jpg` is 7680×2160 on a 5120×1440 screen, so plasmashell decodes 66 MB instead of 29 MB each time the slideshow reaches it. Scale only that file at build time. The PNGs are already 5120×1440 and are copied unchanged:

```nix
# modules/desktops/plasma/home/workspace.nix (add pkgs to the arguments)
wallpaperSlideShow.path = "${pkgs.runCommand "wallpapers" { nativeBuildInputs = [ pkgs.imagemagick ]; } ''
  mkdir $out
  cp ${../../common/files/Wallpapers}/*.png $out/
  magick ${../../common/files/Wallpapers}/7.jpg -resize '5120x1440^' -gravity center -extent 5120x1440 -quality 92 $out/7.jpg
''}";
```

The option only takes a path or string, hence the `"${…}"`.

- **Fonts:** 1–5 MB per GUI process. Loses rare scripts that only unifont covered (they become boxes), and the TeX Gyre fonts that documents asking for them used.
- **Wallpaper:** a 30–60 MB lower peak when 7.jpg is shown. 7.jpg is re-encoded once; it has the same 32:9 shape, so nothing is cropped.

### 2.9 Logs

```nix
services.journald.settings.Journal = {   # merges with nixpkgs' default Audit = "keep"
  SystemMaxUse = "256M";
  SystemMaxFileSize = "32M";
  MaxRetentionSec = "1month";
};
```

- **Saves:** 10–40 MB of mapped journal in journald, and faster `journalctl`. `services.journald.extraConfig` no longer exists in this nixpkgs.

### 2.10 Boot path

```nix
# modules/system/network.nix
networking.nftables.enable = true;     # one atomic `nft -f` instead of ~50 iptables calls on the sysinit path

# modules/system/boot.nix
boot.bcache.enable = false;            # probe-bcache runs for every block device, in the initrd and after
boot.loader.timeout = 1;               # 5 s by default; hold a key for the menu
boot.consoleLogLevel = 3;              # emitted as loglevel=3 after kernelParams, so it wins over quiet's level
# and add "quiet" to the existing boot.kernelParams list
```

Without `quiet`, systemd (in the initrd and after) prints about 150 status lines. PID 1 writes each one synchronously to the console, where fbcon draws and scrolls it on a 5120×1440 framebuffer, on the critical path to the greeter. With `quiet`, systemd only prints failures. `journalctl -b` keeps everything. To debug a boot, remove `quiet` once in systemd-boot's `e` editor. Add `systemd.show_status=auto` too if "A start job is running…" lines for slow units are wanted.

Only after `lsblk -o NAME,TYPE,FSTYPE` on the machine shows no LVM, LUKS or dm devices (the evaluation used a stub `hardware-configuration.nix`):

```nix
services.lvm.enable = false;           # dm/lvm udev rules on every block event, smaller initrd
systemd.shutdownRamfs.enable = false;  # no copy of systemd-shutdown into /run/initramfs at each shutdown
```

- **Saves:** 0.3–1.5 s of CPU per boot, 4 s of menu wait, and 0.1–0.5 s per shutdown. Measure with `systemd-analyze` before and after.
- **Loses:** boot messages no longer scroll by on screen.

### 2.11 Fold system-tuning into `boot.kernel.sysctl`

Every value in `system-tuning/script.sh` is static, and `is_laptop` can be `config.dotfiles.hardware.formFactor == "laptop"` at build time. Today the service starts bash and sysctl at every boot and switch. It also waits for, and pulls in, NetworkManager for no sysctl reason. `systemd-sysctl` applies the same keys early in boot, and to network interfaces as they appear.

No key needs `lib.mkForce`. NixOS sets `kptr_restrict`, `max_map_count`, `disable_ipv6` and `core_pattern` with mkDefault. `net.core.rmem_max`/`wmem_max` take the highest value defined, so mkForce would only throw away a higher value from another module. Evaluated: the folded set renders the same values as the script.

```nix
# modules/performance/system-tuning.nix
{ lib, helpers, ... }: {
  boot.kernel.sysctl = {
    "vm.compaction_proactiveness" = 0;
    "vm.max_map_count" = 2147483642;
    # ...every remaining line of script.sh as "key" = value;
    "net.ipv4.tcp_rmem" = "4096 87380 16777216";
    "kernel.core_pattern" = "|/dev/null";
  };
}
```

Then delete `script.sh` and the service.

Lines to drop rather than fold:

- **`ksm/run=0`:** the kernel default, and `hardware.ksm` is off.
- **`kernel.watchdog` and `kernel.nmi_watchdog`:** already on the kernel command line.
- **`fs.inotify.max_user_watches`:** NixOS already sets 524288.
- **`fs.file-max = 2097152`:** lower than the maximum systemd sets at boot, so folding it would *reduce* the limit.
- **`kernel.timer_migration`:** leave the kernel default. Since kernel 6.9 it only affects hrtimers, so the script's comment no longer applies either way.

One ordering change to check: the script ran after NetworkManager, while systemd-sysctl runs before it. NetworkManager sets the per-device `disable_ipv6` for connections whose `ipv6.method` isn't `disabled` or `ignore`. After switching, check `sysctl net.ipv6.conf.<interface>.disable_ipv6`. If IPv6 came back, use `networking.enableIPv6 = false` instead of the sysctl pair.

- **Saves:** 20–40 ms per boot and switch, one unit, and an ordering edge on NetworkManager.

### 2.12 Smaller items

| Change | Where | Gain | Note |
|---|---|---|---|
| `MALLOC_ARENA_MAX=2` for lactd | `systemd.services.lactd.environment.MALLOC_ARENA_MAX = "2";` | Fewer fragmented glibc arenas | lactd is in `systemd.packages`, so it gets a drop-in by itself. Not for plasmashell or kded6: they pass their environment to every app they launch. |
| `nix.daemonCPUSchedPolicy = "batch"; nix.daemonIOSchedClass = "idle";` | `modules/system/nix.nix` | Your own `nix build`/`nix shell` builds stop competing with the game and desktop | Root jobs already run in `background.slice`. The I/O class only matters on SATA disks; NVMe with the `none` scheduler ignores it. |
| `systemd.slices.background.sliceConfig.MemoryHigh = "4G";` | `modules/services/maintenance.nix` | Upgrades, GC and optimise reclaim within their own cgroup first, instead of evicting the desktop's and Steam's page cache | Throttles, never kills. Counts anonymous memory as well as page cache; an absolute size that an evaluation (1.5–3 GB) fits in on any machine. |
| `services.upower.noPollBatteries = lib.mkIf (config.dotfiles.hardware.formFactor != "laptop") true;` | `modules/desktops/common/system.nix` | Periodic peripheral battery refresh | HID batteries report by uevent |
| `networking.networkmanager.unmanaged = lib.mkIf (config.dotfiles.hardware.formFactor != "laptop") [ "type:wifi" ];` | `network.nix` | No Wi-Fi scans, and wpa_supplicant is never D-Bus activated | **Not applied.** Only after `nmcli device` shows no Wi-Fi device on the desktop; otherwise it leaves Wi-Fi offline. |
| udev hdparm rule: `ACTION=="add"` instead of `"add\|change"` | `udev.nix` | A few forks per trigger | |
| GameBoost patterns built in Nix and validated in the derivation; ExecStart runs `gameboostd` directly | `gameboost/default.nix` | One bash and one `gameboostd -n` per boot | A bad pattern then fails the build, not the service |

## Phase 3: GameBoost does more, only while a game runs

All of these reuse GameBoost's existing start/exit hooks, state files under `/run/gameboost` and the restore path. So they apply and undo by themselves, including after a GameBoost crash (`ExecStopPost`). Every new start.sh step goes **after** `set_cpu_performance`, `set_gpu_performance` and `hold_wakeup_latency`, next to `stop_cups`, and anything that can block runs in the background. The boost itself is never delayed.

### 3.1 Freeze maintenance that is already running

The maintenance gate only blocks *new* runs. An upgrade, GC or optimise that is already running keeps taking idle cores, memory bandwidth and I/O beside the game (`CPUWeight=idle` doesn't stop that). Freeze `background.slice` with the cgroup freezer and thaw it at game exit. systemd refuses to freeze individual units that have a pending job or aren't active, but the slice covers all of them, and units started into a frozen slice start frozen.

```bash
# start.sh
FROZEN=/run/gameboost/frozen
freeze_maintenance() {
    systemctl is-active --quiet background.slice || return 0
    : > "$FROZEN"
    # The freeze reply waits until the cgroup is frozen; never block start.sh on it.
    systemctl freeze background.slice 2>/dev/null &
}
```

```bash
# exit.sh: call before start_cups and resume_deferred_upgrade
FROZEN=/run/gameboost/frozen
thaw_maintenance() {
    [ -f "$FROZEN" ] || return 0
    rm -f "$FROZEN"
    systemctl thaw background.slice 2>/dev/null
}
```

fstrim and fwupd refreshes are left out on purpose:

- **fstrim:** its discard runs inside a kernel ioctl, which the freezer can't stop.
- **fwupd refreshes:** `fwupd-refresh` is only the client. The work happens in `fwupd.service`, which must never be frozen because it may be flashing a device.

Both are already game-gated and short. So don't move fstrim into `background.slice`.

- **Saves:** rarely anything, but a lot when it does: several cores for minutes when a game overlaps an upgrade.
- **Loses:**
  - A frozen download can time out; nixos-upgrade then retries in 1 h (`Restart=on-failure`).
  - A frozen GC holds Nix's GC lock, so a manual `nix build` during the game waits.
- **Test on the machine:** start `nix-optimise`, start a game, check `systemctl status background.slice` shows frozen, quit, check it is thawed.

### 3.2 Thunderbird and qBittorrent at the lowest priority

As decided, Thunderbird is not frozen and stays usable. It and qBittorrent drop to the lowest CPU priority a cgroup can have: `cpu.idle = 1` makes the cgroup SCHED_IDLE, so it only runs on CPU time nothing else wants, and `cpu.weight = 1` is the fallback.

Match on the cgroup path, not the process name. The processes are `.thunderbird-wr` and `.qbittorrent-wr`, the binary wrappers' children. Run this after `boost_tree`, so the game's cgroups (in `CG_DONE`) and their parents are never touched:

```bash
# start.sh
# is_game_cg PATH: PATH (relative to /sys/fs/cgroup) is, or contains, a game cgroup.
is_game_cg() {
    local k
    for k in "${!CG_DONE[@]}"; do [[ $k == "$1" || $k == "$1"/* ]] && return 0; done
    return 1
}

deprioritize_background() {
    local cg
    for cg in /sys/fs/cgroup/user.slice/user-*.slice/user@*.service/app.slice/app-*[tT]hunderbird* \
              /sys/fs/cgroup/user.slice/user-*.slice/user@*.service/app.slice/app-*[qQ][bB]ittorrent*; do
        [ -d "$cg" ] || continue            # an unmatched glob stays literal
        is_game_cg "${cg#/sys/fs/cgroup}" && continue
        set_saved "$cg/cpu.weight" 1
        set_saved "$cg/cpu.idle" 1
    done
}
```

In `exit.sh`, add `*cpu.idle*` to the pattern in `set_cpu_governor`'s `restore_saved` call, next to `*cpu.weight*`.

- **Effect:** qBittorrent hashing and Thunderbird syncs run only on CPU time the game leaves free. Mail still arrives, notifications still show, and the window still opens. It may react a little slower while the game keeps every core busy.
- **Excluded:** Discord (voice) and Steam (the game's own cgroup).

### 3.3 Reclaim idle apps' memory at game start

As decided, GameBoost moves cold memory of other apps into zram while the game loads, instead of the kernel doing it mid-game under pressure. Run it in the background at idle priority:

```bash
# start.sh
reclaim_idle_apps() {
    local cg cur
    for cg in /sys/fs/cgroup/user.slice/user-*.slice/user@*.service/app.slice/*/; do
        cg=${cg%/}
        is_game_cg "${cg#/sys/fs/cgroup}" && continue   # the game and Steam's scope (3.2's helper)
        read -r cur 2>/dev/null < "$cg/memory.current" || continue
        ((cur > 64 * 1024 * 1024)) || continue
        # 25% of the app's memory; MGLRU picks the coldest pages. EAGAIN when it
        # can't reclaim that much is harmless.
        echo "$((cur / 4)) swappiness=200" > "$cg/memory.reclaim" 2>/dev/null ||
            echo "$((cur / 4))" > "$cg/memory.reclaim" 2>/dev/null
    done
}
# in main(), after the boost:
( chrt -i -p 0 $BASHPID >/dev/null 2>&1; reclaim_idle_apps ) &
```

- **Saves:** an estimated 0.3–0.7 GB more free RAM for the game, and fewer reclaim stalls mid-game. It costs 0.5–2 s of zstd compression at idle priority during loading.
- **Loses:** the first alt-tab back to a reclaimed app faults pages in from zram (a short hitch). Check that the `swappiness=` key is accepted with one manual write first.

### 3.4 Desktop trims during games

As decided, these are not permanent. GameBoost unloads them at game start and loads exactly what it unloaded at exit:

- **KWin effects:** shakecursor (a check on every mouse movement), fullscreen (animates the game's fullscreen switch), maximize, windowaperture, dimscreen and startupfeedback. Each scripted effect has its own JS engine in KWin.
- **The freespacenotifier kded module:** its 1-minute disk check.

The game runs as the desktop user, so the user comes from the game's PID. The D-Bus calls use `notify.sh`'s `as_user` helper (move it to a small shared file that start.sh, exit.sh and notify.sh source):

```bash
# start.sh
DESKTOP=/run/gameboost/desktop
TRIM_EFFECTS=(shakecursor fullscreen maximize windowaperture dimscreen startupfeedback)

trim_desktop() {
    local uid gid e r
    read -r uid gid < <(stat -c '%u %g' "/proc/$1" 2>/dev/null) || return 0
    ((uid >= 1000)) || return 0
    printf '%s %s\n' "$uid" "$gid" > "$DESKTOP"
    for e in "${TRIM_EFFECTS[@]}"; do
        r=$(exec 2>/dev/null; as_user "$uid" "$gid" busctl --user call org.kde.KWin /Effects org.kde.kwin.Effects isEffectLoaded s "$e")
        [[ $r == "b true" ]] || continue
        as_user "$uid" "$gid" busctl --user call org.kde.KWin /Effects org.kde.kwin.Effects unloadEffect s "$e" >/dev/null 2>&1 &&
            echo "effect $e" >> "$DESKTOP"
    done
    r=$(exec 2>/dev/null; as_user "$uid" "$gid" busctl --user call org.kde.kded6 /kded org.kde.kded6 unloadModule s freespacenotifier)
    [[ $r == "b true" ]] && echo "kded freespacenotifier" >> "$DESKTOP"
}
# in main(), after the boost:
trim_desktop "$1" &
```

```bash
# exit.sh
DESKTOP=/run/gameboost/desktop
restore_desktop() {
    local uid gid kind name
    [ -f "$DESKTOP" ] || return 0
    { read -r uid gid
      while read -r kind name; do
          case $kind in
              effect) as_user "$uid" "$gid" busctl --user call org.kde.KWin /Effects org.kde.kwin.Effects loadEffect s "$name" ;;
              kded) as_user "$uid" "$gid" busctl --user call org.kde.kded6 /kded org.kde.kded6 loadModule s "$name" ;;
          esac >/dev/null 2>&1
      done; } < "$DESKTOP"
    rm -f "$DESKTOP"
}
```

Only effects that were loaded are unloaded, and only those are loaded again. An effect turned off in System Settings stays off.

- **Saves (during games):** the per-motion shake check, 5–15 MB in kwin_wayland, the fullscreen animation on every mode switch, and 60 wakeups an hour.
- **Loses (during games only):** those animations, shake-to-find, and the low-disk warning. If the session is gone by exit, nothing is reloaded, which is harmless, since the next login loads everything anyway.
- **Test on the machine:** `qdbus org.kde.KWin /Effects org.kde.kwin.Effects.loadedEffects` and `qdbus org.kde.kded6 /kded loadedModules` during and after a game.

## Phase 4: kernel and systemd manager

Into the existing blocks in `modules/system/boot.nix` (a second `boot.kernelParams` or `boot.blacklistedKernelModules` in the same file is a duplicate-attribute error):

```nix
# existing boot.kernelParams list, add:
"kfence.sample_interval=0"    # no KFENCE pool or 10/s sampling timer; a no-op if the kernel lacks CONFIG_KFENCE
"audit=0"                     # nothing uses audit; makes it definitive

# existing systemd.settings.Manager block, add:
DefaultIPAccounting = false;  # nixpkgs sets it true with mkDefault

# existing boot.blacklistedKernelModules list, add:
"sp5100_tco"                  # AMD chipset watchdog; iTCO_wdt is already blacklisted

# with the sysctls (2.11):
"vm.watermark_boost_factor" = 0;   # with zram: no reclaim bursts after fragmentation events
```

In another file, for example `modules/hardware/bluetooth.nix`:

```nix
boot.blacklistedKernelModules = lib.optionals (!config.hardware.bluetooth.enable) [ "btusb" "bluetooth" ];
```

What each does:

- **IP accounting:** turning it off removes two BPF programs per unit (ingress and egress) that run on every packet at each cgroup level. That is about 1–3% of a core during a 1 Gbit/s Steam download, plus 1–2 MB.
- **Modules:** blacklist `kvm_amd` and `kvm` too, but only if no VMs or emulators are used. Check `lsmod` first; modules that aren't loaded cost nothing.

**threadIrqs follows xhciIrqPriority** (decided). In `modules/performance/latency.nix`, set `threadIrqs`'s `default = config.latency.xhciIrqPriority.enable;`. Evaluated: no recursion, and `threadirqs` leaves the command line while `xhciIrqPriority` is off. That saves one thread wake-up and two context switches per interrupt (8,000/s with an 8 kHz mouse), about 0.2–1% of a core. Update latency.md's table row to "follows `xhciIrqPriority`" and measure as latency.md describes.

**Give back huge pages that are mostly empty.** The CachyOS kernel uses THP=always with `max_ptes_none = 511` (check on the machine; the stub hides the kernel config). With 511:

- khugepaged collapses 2 MiB regions that are almost entirely empty;
- the underused-THP shrinker never splits a mostly-zero huge page (partly unmapped ones are still split).

Set `max_ptes_none` to 409. Also set `max_ptes_swap` to 0, so khugepaged doesn't decompress pages from zram just to build a huge page:

```nix
systemd.services.thp-max-ptes = let d = "/sys/kernel/mm/transparent_hugepage/khugepaged"; in {
  description = "Let the THP shrinker split mostly-empty huge pages";
  wantedBy = [ "multi-user.target" ];
  unitConfig.ConditionPathExists = "${d}/max_ptes_none";
  serviceConfig = {
    Type = "oneshot";
    RemainAfterExit = true;
    ExecStart = "${pkgs.runtimeShell} -c 'echo 409 > ${d}/max_ptes_none; echo 0 > ${d}/max_ptes_swap'";
    ExecStop = "${pkgs.runtimeShell} -c 'echo 511 > ${d}/max_ptes_none; echo 64 > ${d}/max_ptes_swap'";
  };
};
```

**Saves:** tens to a few hundred MB under memory pressure.

Two more boot parameters remove per-event accounting. Each has an interaction:

| Parameter | Removes | Interaction |
|---|---|---|
| `cgroup_disable=pressure` | Per-cgroup PSI updates on every context switch, for every ancestor cgroup (app scopes are 5–7 levels deep). About 0.3–1.5% of a core at gaming switch rates. `/proc/pressure` stays. | systemd-oomd is off, and nothing in the repo reads `*.pressure`. systemd's `MemoryPressureWatch=` falls back to the global `/proc/pressure/memory`, so journald, logind and the user manager still trim caches under pressure, just not per cgroup. |
| `cgroup.memory=nokmem,nosocket` | Charging every slab object and socket buffer to a cgroup. 5–30 MB of per-object pointers, plus CPU per allocation. | Dentries and inodes created by nix-optimise and GC no longer count against `background.slice`'s `MemoryHigh` (2.12). Page cache still does. |

## Round 2

A second pass over areas round 1 didn't cover: system services, rebuild and boot, kernel and VM tunables, Plasma internals, graphics and gaming, apps in depth, audio and input, network and storage, and a file-by-file walk of the repo. Each area combined online research (upstream source, docs, trackers) with the evaluated config. An independent skeptic then tried to refute each idea and evaluated each change in a copy of the repo. Ideas that didn't survive are under [Considered and left out](#considered-and-left-out), so they aren't researched again. All figures are estimates.

### R2.1 Kernel and memory

| Change | Where | Saves | Loses |
|---|---|---|---|
| `sysctl.vm.mem_profiling=never` on the kernel command line. nixpkgs' common kernel config turns memory-allocation profiling on by default for kernels ≥ 6.10; CachyOS and Arch leave it off. | `modules/system/boot.nix` | About 0.2% of RAM in `page_ext` from boot (~32 MB on 16 GB) plus slab extension vectors (none at all with `cgroup.memory=nokmem`), and a counter update on every page and slab allocation | `/proc/allocinfo` reports nothing (only kernel developers read it) |
| khugepaged `defrag` 0: collapses use free 2 MiB blocks only, without direct reclaim into zram or compaction | `modules/performance/kernel-trim.nix` (the existing `thp-max-ptes` oneshot) | Under memory pressure only: khugepaged no longer pushes other apps into zram or migrates foreground pages to build a huge page | Fewer collapses on fragmented memory after long uptimes. Page-fault THP (`defrag` = `madvise`, latency.md) is unchanged. |
| pipewire-pulse: `GLIBC_TUNABLES=glibc.malloc.mmap_threshold=1048576` | `modules/system/audio.nix` | 4–8 MB: each stream's 4 MiB ring buffer goes back to the kernel when the stream closes, and short streams (notification sounds) no longer cost a fully memset 4 MiB. glibc's sliding threshold otherwise moves them onto the heap after the first one is freed. | Nothing. pipewire-pulse starts no other programs, and its realtime thread never allocates. |
| qBittorrent `Session\DiskQueueSize` = 64 MiB | `modules/bundles/downloads/home/qBittorrent` (crudini step and seed) | ~30 MB lower peak RSS while downloading. libtorrent 2.1 raised the default to 100 MiB (from 1 MiB). | 64 rather than 32 MiB keeps big pieces on fast links at full speed. |

### R2.2 Boot, disks and local builds

- **`rootflags=noatime` removed** (`modules/system/boot.nix`). It never did anything: NixOS boots with `root=fstab`, and systemd-fstab-generator uses `rootflags` only for a `root=` device. Mounts keep the kernel default, `relatime` (atime written at most once a day per file). Real `noatime` was tried and left out; see [Considered and left out](#considered-and-left-out).
- **Performance governor without cpupower** (`modules/system/boot.nix`). `powerManagement.cpuFreqGovernor` installs cpupower, which nixpkgs builds from the kernel's own source tree. For the CachyOS kernel that tree is on no binary cache, so every kernel update (about weekly) downloaded the kernel source, unpacked and patched about 1.5 GB, and compiled cpupower. `cpu-governor.service` writes `performance` to the same sysfs files at the same point in boot. Lost: the `cpupower` command (`nix shell nixpkgs#linuxPackages.cpupower` when needed).
- **unrar without libunrar.so** (`modules/desktops/common/home/default.nix`). unrar is unfree, so it is never on cache.nixos.org and is compiled here after every stdenv change. nixpkgs compiles its sources twice, the second time for `libunrar.so`, which nothing here loads (Ark runs the `unrar` binary; winetricks uses unrar-free). Building only the binary takes ~49 s of CPU instead of ~96 s per rebuild; `bin/unrar` is byte-identical. Lost: `lib/libunrar.so` in the user profile (`/etc/profiles/per-user/<user>/lib`).
- **Mesa shader cache 5 GB** (`modules/hardware/gpu.nix`, `MESA_SHADER_CACHE_MAX_SIZE`). The per-user cache is shared by the desktop, Faugus/umu games and Minecraft, and at the 1 GB default a large game evicts its own shaders and compiles them again on the next run. Steam games have their own per-game cache, for which Steam already sets 5G. Disk only; the cache index is a fixed 1.3 MB.

### R2.3 Background helpers

- **powerdevil without libddcutil** (`POWERDEVIL_NO_DDCUTIL=1`, a drop-in in `modules/desktops/plasma/system.nix`). libddcutil 3.0.2 keeps a display-recheck thread that wakes every 100 ms for the whole session (~10 wakeups/s outside games). DDC/CI brightness needs read/write `/dev/i2c-*`, which only `hardware.i2c` grants here, so it can't work anyway. The drop-in exists only while `hardware.i2c.enable` is false.
- **Dolphin's FileManager1 daemon ends 15 minutes after it started** (drop-in in `modules/desktops/plasma/system.nix`). "Show in folder" from Firefox, Thunderbird, qBittorrent, Plasma notifications or the portal D-Bus-activates `dolphin --daemon`, which then never exits (10–25 MB private). The folder windows it opens run as their own app units and stay open, and the next call starts the daemon again. The limit is a fixed deadline from the daemon's start, not an idle timer. That only matters for a Properties dialog requested over FileManager1 (`ShowItemProperties`), which runs inside the daemon and closes at the deadline; nothing here makes that call, since apps open Properties themselves.
- **No duplicate reverse-path check** (`networking.firewall.checkReversePath = false`). The kernel already does loose reverse-path filtering (systemd's `50-default.conf` sets `rp_filter=2` per interface, and the kernel takes the higher of `all` and the interface). The nftables loose chain repeated it with a FIB lookup per received packet. IPv6 has no kernel equivalent, but on a single uplink with a default route the loose check accepts every source address anyway (NetworkManager can turn IPv6 back on per connection).
- Both drop-ins are raw unit text (`systemd.user.units.<unit>`, `overrideStrategy = "asDropin"`). `systemd.user.services.<unit>.environment` on a unit shipped by a package would also set NixOS's default `PATH`, which the Dolphin daemon would pass to every window it opens.

### R2.4 GameBoost

- **Steam's web helper is paged out during Steam games.** Steam games run inside Steam's own cgroup, which 3.3's reclaim has to skip as a whole, so Steam's library/store/friends browser (`steamwebhelper`) kept 200–400 MB resident during every Steam game. 90 s after the game starts, at idle CPU priority, `pageout.py` moves only those processes' private anonymous memory to zram with `process_madvise(MADV_PAGEOUT)`. The game and the `steam` process (Steam Input) are never touched; non-Steam games are already covered by 3.3. Decided: yes. Loses: the first overlay open (Shift+Tab) or Steam notification afterwards can take a few hundred ms while pages come back. Adds python3 to GameBoost's path.
- **NVMe stays out of deep power states during games for real.** The old step wrote the NVMe class device's runtime-PM files, which don't control APST. Now `pm_qos_latency_tolerance_us` is set to 0 per controller (APST off) and restored at exit; without a saved value, the boot default is written back. Latency, not CPU or RAM; decided: yes.

### R2.5 Steam default Proton without steam-config-nix

Decided: the `steam-config-nix` flake input and its Python patcher are gone. `steam-set-default-proton` (in `modules/bundles/gaming/home/steam.nix`, with `set-default-proton.awk`) writes only the default compatibility tool into `config.vdf`:

- it runs at login, ordered before Steam's autostart unit;
- it matches block names regardless of case (some installs write `"valve"`), as the old patcher did;
- it writes again only when the value in `steam.nix` changes (a stamp holds the last written name), so a different default picked in Steam's settings stays until then;
- it is skipped while Steam runs (Steam rewrites the file on exit) and before Steam's first start (no `config.vdf` yet), and retries at the next login;
- a file with an unexpected layout is left as it is.

This replaces 1.5. It saves the patcher's Python start at each config change and one flake input to fetch and evaluate.

### R2.6 Fixes found on the way

- **Tidal launcher override removed.** It was written to `~/.config/applications`, which no XDG launcher reads, so it never applied. Moving it to `~/.local/share/applications` would have turned on `--no-sandbox` for the first time (a security loss) and dropped the package launcher's icon, `tidal://` handler and window class. Tidal keeps starting exactly as before.
- **Cursor:** `home.pointerCursor`'s `XCURSOR_*` variables only reach `hm-session-vars.sh`, which nothing sources here. That is left as it is, with a comment: exporting them would make KWin ignore the cursor chosen in System Settings.
- **Firefox:** `gpuDecodesAv1` in `firefox.nix`. This GPU (RX 6000 or newer) decodes AV1, so nothing changes; set it to false on a GPU without AV1 decode.

### R2.7 Check on the machine

| Item | Check |
|---|---|
| Memory profiling | `cat /proc/sys/vm/mem_profiling` prints 0; `dmesg \| grep -i 'allocation profiling'` |
| khugepaged | `cat /sys/kernel/mm/transparent_hugepage/khugepaged/defrag` prints 0 |
| Governor | `cat /sys/devices/system/cpu/cpufreq/policy*/scaling_governor`; `systemctl status cpu-governor` |
| Firewall | `sudo nft list chain inet nixos-fw rpfilter` fails; `sysctl net.ipv4.conf.<nic>.rp_filter` prints 2; `ip -6 addr` shows whether NetworkManager turned IPv6 back on (only `ipv6.method=disabled` on the connection keeps it off) |
| powerdevil | `systemctl --user show plasma-powerdevil -p Environment`; its thread list (`/proc/<pid>/task/*/comm`) loses the ddcutil threads |
| Dolphin daemon | after a "Show in folder", `systemctl --user status plasma-dolphin` is active, and 15 min later inactive (not failed) |
| pipewire-pulse | `grep -E 'VmRSS\|RssAnon' /proc/$(pgrep -x pipewire-pulse)/status` before and after a few notification sounds |
| Steam helper page-out | 90 s into a Steam game, `grep VmSwap /proc/$(pgrep -o steamwebhelper)/status` grows |
| NVMe | during a game, `cat /sys/class/nvme/nvme*/power/pm_qos_latency_tolerance_us` prints 0, and after it the old value |
| Steam default Proton | Steam → Settings → Compatibility shows CachyOS Proton; `journalctl --user -u steam-set-default-proton` |
| Discord on Wayland | `xlsclients` with Discord open: if Discord isn't listed it already runs natively, and the "Discord on native Wayland" row below no longer applies |
| btrfs (only if used) | `findmnt -t btrfs -no TARGET,OPTIONS`: see the btrfs row in [Settings only the apps can change](#settings-only-the-apps-can-change) |

## Decided

All decisions from the review, and where they went:

| Question | Decision | In the plan |
|---|---|---|
| Steam on demand | Keep at login | 1.10 only affects laptops on battery |
| `threadIrqs` | Follow `xhciIrqPriority` | Phase 4 |
| Thunderbird during games | Not frozen; lowest priority while usable | 3.2 |
| Reclaim idle app RAM at game start | Yes | 3.3 |
| Stop idle KDE helpers at game start | Yes, but dropped after checking: ksystemstats exits when its last client disconnects, and kscreen-osd 60 s after last use | Considered and left out |
| `init_on_alloc=0`, `mitigations=off` | Neither | Considered and left out |
| KWin animations, low-disk warning | Not permanent; off during games only | 3.4 |
| Task-bar previews | No change (they cost nothing in fullscreen games) | 2.6 |
| Dolphin plugins | Keep | 2.2 |
| Thunderbird global search | Off | 2.7 |
| Tidal local HTTP API | Off | 2.7 |
| Firefox autoplay block | No | 2.7 |
| Faugus auto-updates, auto-close | No | Considered and left out |
| Crash handling | All off | 2.3 |
| Upgrades / fwupd | Upgrades daily (skipping unchanged inputs), fwupd weekly | 1.9, 1.3 |
| xembedsniproxy | Keep | Considered and left out |
| zram algorithm | Keep zstd | Considered and left out |
| Discord flags | None; nothing compiled from source | Later |
| LACT headless daemon | Skip for now | Later |
| Firefox extensions (DuckDuckGo Privacy Essentials, ClearURLs) | Don't touch | Considered and left out |
| Round 2: memory, boot/disk, background helper and fix groups | All applied | R2.1–R2.3, R2.6 |
| Steam web helper page-out during Steam games | Yes | R2.4 |
| GameBoost NVMe step | Fix it | R2.4 |
| steam-config-nix | Replace with an own script that only sets the default Proton | R2.5 |
| lsfg-vk and its UI (built locally) | Keep both | Considered and left out |
| fish completions generated at build | Keep | Considered and left out |
| Firefox AV1 | Stays on (RX 6000 or newer decodes it); a switch is added | R2.6 |
| Proton-CachyOS as a fixed-output download in the v3 repo | Not now: the v3 repo is being updated | Later |

## Settings only the apps can change

None of these can be set from Nix:

- **Steam:**
  - Settings → Interface → turn off GPU-accelerated web views. The CEF GPU process stays (it switches to software compositing), so this saves tens of MB, and the Steam UI and overlay are then drawn by the CPU.
  - Library → Low Performance Mode.
  - Turn off Remote Play and Game Recording if unused.
  - Turn the overlay off per game where it isn't used (100–200 MB per game).
- **Discord:**
  - Voice & Video → noise suppression "Standard" instead of Krisp, if the difference isn't audible to you (Krisp runs a neural network on the CPU for every call).
  - Activity Privacy → stop sharing detected activities. This stops the periodic process-list scan.
  - Accessibility → reduced motion, no GIF autoplay, no animated emoji.
- **Firefox:** check `about:support` that VA-API video decoding is active.
- **Mouse:** an 8 kHz report rate costs interrupts and compositor wake-ups on every movement; 2–4 kHz in the mouse's own tool cuts that. latency.md leaves the rate to you.
- **btrfs (only if `findmnt -t btrfs` lists a mount):** `compress=zstd:1` instead of `compress-force`, no `autodefrag`, and quotas off (`btrfs quota disable`) unless snapshots need them. These live in the hardware configuration, outside this repo.

## Check on the machine before applying

| Item | Check |
|---|---|
| kded list (2.1) | `qdbus org.kde.kded6 /kded org.kde.kded6.loadedModules` before and after |
| Tray (2.6) | `extraItems` in `~/.config/plasma-org.kde.plasma.desktop-appletsrc` |
| Autostarts (1.6) | `systemctl --user list-units 'app-*@autostart.service'`; `pgrep -a kwrited` should print nothing |
| Document portal (1.6) | after: `findmnt /run/user/$UID/doc` prints nothing; dragging from Dolphin to Firefox and Discord still works |
| Login re-runs (1.4) | after a plain reboot, `journalctl --user -b \| grep 'Running script:'` should show nothing but the run-always reset script |
| IPv6 (2.11) | `sysctl net.ipv6.conf.<interface>.disable_ipv6` after the switch |
| LVM, shutdown ramfs (2.10) | `lsblk -o NAME,TYPE,FSTYPE` |
| Wi-Fi chip | `nmcli device` |
| Modules (Phase 4) | `lsmod \| grep -E 'sp5100\|kvm\|btusb'` |
| THP | `cat /sys/kernel/mm/transparent_hugepage/{enabled,khugepaged/max_ptes_none}` |
| Reclaim key (3.3) | one manual `echo "1M swappiness=200" > …/memory.reclaim` on an app cgroup |
| Freeze and desktop hooks (3.1, 3.4) | the tests listed in each item |

## Measuring

Compare before and after on the same kind of session (fresh login, apps settled for 5 minutes, then the same game):

| Measures | Tool |
|---|---|
| RAM per unit and app | `systemd-cgtop -m`, `systemctl --user status`, `smem -tk -c "pid name pss"` (`nixpkgs#smem`) |
| Idle CPU and wakeups | `powertop` (Overview: events/s per process), `pidstat -u 60 1` (`nixpkgs#sysstat`) |
| Boot and login | `systemd-analyze`, `systemd-analyze critical-chain plasmalogin.service`, `systemd-analyze blame`, `systemd-analyze --user blame` |
| What is resident | `systemctl --user list-units --state=running`, `busctl --user list --activatable` |
| Memory pressure | `cat /proc/pressure/memory`, `zramctl` |
| Context switches | `perf stat -e context-switches,cpu-migrations -a sleep 10` during a game |

Undo: `sudo nixos-rebuild switch --rollback`, or pick an older generation in the boot menu. Kernel parameters and module blacklists change at the next boot. Everything else applies and undoes on switch.

## Considered and left out

| Idea | Why not |
|---|---|
| Steam on demand | Decided: Steam stays at login. |
| Stopping ksystemstats and kscreen-osd at game start | They already exit on their own: ksystemstats when its last client disconnects, kscreen-osd 60 s after last use. |
| Freezing Thunderbird during games | Decided: it stays usable at idle priority instead (3.2). |
| Masking xembedsniproxy | Decided: kept, for Wine/X11 tray icons. |
| zram `zstd(level=1)` or `lz4` | Decided: plain zstd stays, so more fits in the same RAM. |
| `init_on_alloc=0`, `mitigations=off` | Decided: no. They remove hardening against real attacks (browser JS, game code from the internet). |
| Firefox autoplay block, Faugus auto-update and auto-close changes | Decided: no. |
| Permanent KWin effect and task-bar trims | Decided: effects go during games only (3.4); task-bar previews stay. |
| Removing dolphin-plugins | Decided: kept. |
| kwrited | Never runs here (its autostart entry is `Type=Service`, which systemd's generator skips). |
| Disabling kactivitymanagerd plugins by config | Plasma 6 loads every plugin and reads no per-plugin `Enabled` key. The existing `what-to-remember = 2` is the control that works. |
| `geotimezoned` kded module | It doesn't autoload. |
| `fs.file-max` in sysctl | It would lower systemd's boot-time maximum. |
| nix-daemon idle stop timer | It races a nix command that is just starting. 1.4 already keeps nix-daemon from starting at boot. |
| Not stopping cups.socket in GameBoost | It costs nothing, and print jobs waiting until the game ends is intended. |
| Trimming Kickoff's KRunner plugins | No idle cost: they only work while you type in Kickoff, and leave nothing running. |
| CPU on `balanced` outside games | latency.md keeps `performance` on purpose, and it is an energy item, not CPU time or RAM. |
| Per-unit `MemoryHigh` instead of the slice | It would leave the upgrade's page cache unbounded, which is the main thing the slice limit protects against. |
| No GTK Settings portal (1.2) | GTK4 host apps (the LACT GUI, ProtonPlus) read GTK settings only through it, and those outrank `settings.ini`. |
| `MALLOC_ARENA_MAX` for plasmashell and kded6 | Every app launched from Plasma, games included, would inherit it. |
| Dropping the DuckDuckGo Privacy Essentials and ClearURLs extensions | Decided: the Firefox extensions stay as they are. |
| Firefox Fission off | The largest Firefox RAM win, but it removes site isolation (Spectre-class protection). |
| Replacing Discord with OpenAsar/Vencord, or Steam with another client | Replaces applications. |
| Discord on native Wayland (`NIXOS_OZONE_WL`) | `XwaylandEavesdropsMouse` suggests X11 push-to-talk on mouse buttons, which native Wayland would break. Round 2: Electron 38 and later choose Wayland on their own, so Discord may already be native; see R2.7. |
| Stopping lactd after applying | It resets the GPU when it exits and re-applies after resume. |
| `rtkit --no-canary` | Saves 0.2 wakeups/s but loses the runaway-RT-thread watchdog. |
| `TimerSlackNSec` on idle daemons | No measurable CPU change. |
| KSM | A few percent at best on Electron/CEF; ksmd wakes about 50/s while scanning. |
| Global `MALLOC_ARENA_MAX`/`GLIBC_TUNABLES` | Games, Wine and Mesa shader threads would inherit it. Firefox and Thunderbird use their own allocator anyway. |
| Shrinking zram (`memoryPercent = 25`) or growing it (100) | Neither cuts overhead: the always-resident table is 0.2% of RAM at 50%. Size is an OOM-headroom choice. |
| Removing the udevadm settle before the greeter | Possible black screen if amdgpu probes late. Measure with `systemd-analyze critical-chain` before considering it. |
| Trimming the initrd (`includeDefaultModules = false`) | Saves 0.1–0.5 s; an unbootable generation if a root driver is missing. |
| Lazy RCU, `nohz_full`, `tsc=reliable` | Extra kthreads, latency risk, or negligible. |
| HM as a user service at login | Would run the activation, and the plasma-manager re-runs it causes, in parallel with Plasma startup at every login. |
| Safe Browsing off | Loses malware protection. |
| `steam_dev.cfg` `unShaderBackgroundProcessingThreads` (round 1, optional) | Steam already defaults to a quarter of the CPUs and pauses shader processing while a game runs. |
| `noatime` on every disk mount (instead of the default `relatime`) | Mesa's multi-file shader cache evicts by atime, so with `noatime` it would throw out old but daily-used shaders first; systemd-tmpfiles would also delete files in `/tmp` and `/var/tmp` that are only read. `relatime` already limits atime writes to once a day per file. |
| userborn instead of the Perl user setup | Tens of ms per boot, still experimental, and a rollback past it can leave new UIDs behind. |
| `programs.fish.generateCompletions = false` | Decided: kept. About a CPU-minute per nixpkgs update, but ~120 commands would lose option completions. |
| Dropping lsfg-vk or its UI | Decided: both kept, although both build locally (~2.3 CPU-minutes per update). |
| Discord VA-API flags | Small gain, risk of video glitches, and it changes Discord's launch flags (declined in round 1). |
| Steam `-cef-disable-gpu`, global overlay off, shader pre-caching off, freezing fossilize | Visible losses, or Steam's watchdog kills a frozen fossilize. |
| Paging out the main `steam` process | It runs Steam Input; only the web helpers are paged out (R2.4). |
| BBR/fq, NIC coalescing and offloads, conntrack notrack, a local DNS cache, `/tmp` on tmpfs, `lazytime`, ext4 `commit` | Defaults already fit, or no CPU/RAM gain on a desktop. |
| pipewire-pulse `pulse.idle.timeout`, resampler quality, `quantum-limit` | Reverted upstream, or audible. |
| etc overlay, `nixos-init`, a different initrd compressor | Hides `/etc/nixos`, experimental, or no measurable gain. |

## Later: needs building from source

Nothing in this list is part of the plan. Each would mean a local build, so they wait until everything above is done and you want to talk about them:

| Item | Gain | Why it needs a build |
|---|---|---|
| LACT headless daemon (daemon from a `--no-default-features` build, GUI unchanged) | 5–15 MB in lactd | A local Rust build at every lact update; not cached |
| Look clipboard poll: remove `linows_backend::clipboard::start_monitor();` (or raise `POLL_MS` from 500 to 2000) in the v3 repo's lookapp override | 2 wakeups/s in Look, plus 2 clipboard transfers/s in whichever app owns the clipboard | Patching Look's source means rebuilding it |
| A slimmer CachyOS kernel config (drop unused drivers and debug options) | Smaller kernel and initrd, less boot work | A full kernel build at every kernel update |
| pipewire-pulse: 1–2 MiB ring buffers for playback and record streams (uploads keep 4 MiB) | 2–3 MiB per open stream | A patched pipewire build |
| Kernel: `MEM_ALLOC_PROFILING` off, `MODULE_COMPRESS_ZSTD` | The boot parameter (R2.1) already turns profiling off; this would drop the rest | A kernel config change, in the v3 repo |
| Proton-CachyOS as a fixed-output download in the v3 repo | ~50 s of CPU and 1.6 GB written per stdenv update | Decided: later, while the v3 repo is being updated |
| NetworkManager without unused VPN/plugin support | A few MB | A rebuilt NetworkManager |
| Discord flags (`--js-flags=--optimize-for-size --renderer-process-limit=1`; `--disable-gpu`) | 30–80 MB; `--disable-gpu` another 80–200 MB | Declined. Kept for reference: it would go into the 2.7 overlay's `.override { commandLineArgs = …; }`, which only changes the wrapper. |

## Rough total

Phases 1 and 2, as decided:

- **RAM:** about 150–400 MB less resident at idle. That comes from cupsd and colord, the document portal, the kded modules, the auto-added tray applets, WirePlumber's monitors, speech-dispatcher, Tidal's server, the Firefox spares, Thunderbird's indexer and the journal. nix-daemon's 10–30 MB is gone too.
- **Boot and login:** a few seconds shorter. 2–5 s less CPU per boot, and another 1–4 s per login from the plasma-manager re-runs, the splash and DrKonqi.
- **Per event:** no BPF accounting per packet (Phase 4), no shell script per network event, and no IRQ thread wake-up per interrupt while `xhciIrqPriority` is off.
- **Background:** Tidal's polling halved and throttled when hidden; no Gloda indexing bursts; no daily re-evaluation of an unchanged system.

Phase 3, during games only:

- no shake check per mouse movement;
- background apps on idle CPU;
- 0.3–0.7 GB of cold app memory moved to zram while loading;
- maintenance frozen.

Round 2:

- **RAM:** 4–8 MB in pipewire-pulse, ~32 MB of `page_ext` on 16 GB, the Dolphin daemon's 10–25 MB after use, and 200–400 MB of Steam's web helper in zram during Steam games.
- **Background:** ~10 wakeups/s fewer in powerdevil, no FIB lookup per received packet.
- **Rebuilds:** no local cpupower build per kernel update, and one flake input fewer.

All of these are estimates until measured as above.
