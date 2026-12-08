# NixOS dotfiles

NixOS setup with Stilra, KDE Plasma, and COSMIC tuned for gaming, with GameBoost, an automatic performance mode for games.

## Install

On a fresh NixOS install (it keeps using `/etc/nixos/hardware-configuration.nix`):

```bash
nix-shell -p git --run "git clone https://github.com/HenrikDK2/nixos-dotfiles $HOME/nixos"
```

Edit `~/nixos/settings.nix` first (at least the user name, see [Configuration](#configuration)), then:

```bash
sudo NIX_CONFIG="experimental-features = nix-command flakes" nixos-rebuild boot --impure --flake ~/nixos#nixos
reboot
```

The new generation is used from the next reboot. Later changes are applied with `nix-switch`, from any directory. The system also upgrades itself automatically once a day, never while a game is running.

## Configuration

`settings.nix` is the only file to edit. It is plain data, checked against `modules/options.nix`, so a misspelt key or bundle name is an evaluation error.

```nix
{
  desktop = "stilra";                 # or "plasma" or "cosmic"

  users.henrik = {
    initialPassword = "1234";         # first login only
    groups = [ "networkmanager" "wheel" ];
    git = { name = "HenrikDK2"; email = "..."; };
    bundles = [ "gaming" "development" "media" "communication" "downloads" ];
  };

  # display.scale = 1.25;             # optional, see below
}
```

- **`desktop`**: `"stilra"` (default), `"plasma"`, or `"cosmic"`.
- **`users.<name>`**: one entry per account.
  - `initialPassword` is only used when the account is created. Set your own with `passwd` afterwards; changing it here later does nothing.
  - `groups`: extra groups (`wheel` for sudo, `networkmanager` to change networks).
  - `git`: `user.name` and `user.email` for git.
  - `bundles`: which apps this user gets, from the table below. A bundle's system side (such as 32-bit graphics for gaming) is turned on when any user has it.
- **`display.scale`**: one fixed scale for every monitor in Stilra or Plasma. Stilra defaults to 1.15 and Plasma scales automatically.

Every user gets Firefox, git, micro, fastfetch and the fish shell, plus GameBoost, the performance tuning and the automatic maintenance, which are always on.

| Bundle | Installs |
|---|---|
| `gaming` | Steam (started at login, CachyOS Proton x86-64-v3 as the default compatibility tool), Faugus Launcher, gamescope, protontricks, ProtonPlus, lsfg-vk with its UI, `ffxi-backup`. System side: 32-bit graphics and ALSA, ntsync, Steam controller udev rules, Proton environment (Wayland, WoW64, low-latency DXVK) |
| `development` | Zed (telemetry and AI off), Node.js, Python 3 with numpy |
| `media` | mpv (GPU video decoding), TIDAL Hi-Fi |
| `communication` | Discord and Thunderbird (telemetry off), both started at login |
| `downloads` | qBittorrent, with a theme, search plugins and preset settings |

### Detected automatically

At build time (builds run with `--impure`):

- **Laptop or desktop**: a battery under `/sys/class/power_supply` means a laptop (GameBoost and the autostart apps then take battery power into account).
- **GPU vendor**: from the kernel driver that has a GPU bound (amdgpu/radeon, nvidia/nouveau, i915/xe). Hybrid laptops get both.
- **Flake location**: the checkout the rebuild runs from; else the one the running system was built from, so `nix-switch` works from any directory; else `~/nixos` of the user running sudo or of a listed user. Only a checkout of this repository counts (same `flake.nix`). Auto-update and `nix-switch` use it.

At login:

- **Monitors** (Plasma): each monitor's scale follows its native pixel count: 2560x1440 and smaller is 1.0, 5120x1440 is 1.15, 3840x2160 is 1.2 (linear, rounded to 0.05). `display.scale` overrides it. Wallpapers are cropped to the largest monitor, once per resolution. COSMIC keeps its own display settings.

If a detected value is wrong, pin it in `settings.nix`:

```nix
hardware.gpu = [ "amd" ];             # "amd", "nvidia" and/or "intel"
hardware.formFactor = "laptop";       # or "desktop"
hardware.nvidiaLegacy = true;         # NVIDIA GTX 900/1000 series or Titan V
```

NVIDIA cards get the current driver with its open kernel module (GTX 16xx/RTX 20xx and newer). Older ones need `hardware.nvidiaLegacy`, which can't be detected.

### Switching desktop

Set `desktop` in `settings.nix`, run `nix-switch` and reboot. COSMIC is a working base; Plasma has most of the tuning.

### Adding a user

Add another entry under `users` in `settings.nix` and run `nix-switch`:

```nix
users.alice = {
  initialPassword = "changeme";
  bundles = [ "media" ];
};
```

The account is created with that password, and gets the shared Home Manager setup with the apps of its bundles.

## Repository layout

```
settings.nix            the one file to edit
flake.nix               inputs, and the system built from settings.nix and modules/
modules/                what the system does
  options.nix           every dotfiles.* option settings.nix can set
  system/               boot, audio, networking, Nix, accounts, shell, nix-session
  services/             GameBoost, automatic updates, scheduled maintenance
  performance/          latency, kernel and sysctl tuning, swap (with latency.md)
  hardware/             GPU configuration, peripheral udev rules
  desktops/common/      shared desktop services, fonts, printing, cursor;
                        files/ holds theme.nix (terminal palette) and the wallpapers
  desktops/plasma/      KDE Plasma, configured with plasma-manager
  desktops/cosmic/      COSMIC
  desktops/stilra/      Stilra compositor, greeter, and per-user settings by topic
  bundles/<bundle>/     optional app bundles: home/ is per user, system.nix is system-wide
  home/                 Home Manager options and what every user gets
internal/               plumbing; not needed to change a setting
  modules/              module arguments, Home Manager wiring, autostart conversion,
                        the x86-64-v3 cache, the one remaining overlay
  packages/             every package that isn't plain nixpkgs (the `flakePkgs` argument)
  lib/                  module discovery, hardware detection, theme converters
  tests/                fingerprint.nix, diff.py and matrix.nix
```

Desktop and bundle modules are meant to read as settings. Code that converts settings into what an upstream tool expects goes in `internal/modules/` or `internal/lib/`, and packages that aren't plain nixpkgs go in `internal/packages/`. Modules take a few extra arguments for that:

- `host`: `host.isStilra`, `host.isPlasma`, `host.isCosmic`, `host.isLaptop`, `host.gpu`, `host.scale`
- `user` (Home Manager): `user.has "gaming"` for the user's bundles
- `flakePkgs`: packages from this repo or another flake (`pkgs` is always nixpkgs)
- `theme`: the terminal palette and wallpapers

An app started at login is declared next to its package, with where it opens on Stilra:

```nix
dotfiles.autostart.steam = {
  name = "Steam";
  exec = "${pkgs.steam}/bin/steam";
  minimizedFlag = "-silent";          # Plasma and COSMIC: start in the tray
  workspace = 2;                      # Stilra: open on workspace 2, tile 3
  tileSlot = 3;
};
```

The flake discovers the modules under `modules/` and `internal/modules/` recursively. Conditional modules use the `dotfiles.*` options to decide when to apply. A path with a `home` folder in it (or a file named `home.nix`) is a Home Manager module shared by every user. Other discovered modules are NixOS modules. A folder with a `default.nix` contributes that entry point, which can import its siblings. Discovery skips `files/` folders, which hold data, and hidden directories.

GameBoost runs as a system service independently of the optional gaming bundle.

## Testing a change

`internal/tests/fingerprint.nix` evaluates the system into an order-independent summary (kernel, packages, units, `/etc`, users, each user's Home Manager setup), and `internal/tests/diff.py` compares two of them. Run both from the repository root, and `git add` new files first (the flake only sees tracked files):

```bash
nix eval --impure --json --expr 'import ./internal/tests/fingerprint.nix { }' > /tmp/before.json
# ...make the change, git add -A...
nix eval --impure --json --expr 'import ./internal/tests/fingerprint.nix { }' > /tmp/after.json
python3 internal/tests/diff.py /tmp/before.json /tmp/after.json
```

No output means nothing changed. A changed `/toplevel`, `/etc/profiles/per-user/*` or `/home/*/files` on its own comes from package order and is fine when the sorted package lists match. The GPU and form factor are pinned (AMD desktop), so the result is the same on any machine.

`internal/tests/matrix.nix` evaluates the configuration under other settings (Plasma, COSMIC, Stilra, a user without bundles, a second user, laptop with NVIDIA, Plasma laptop, older NVIDIA, Intel, no GPU, a misspelt bundle, flake location) and lists, per case, the checks that failed:

```bash
nix eval --impure --json --expr 'import ./internal/tests/matrix.nix { }'
```

## Temporary apps (nix-session)

`nix shell .` only lasts for one terminal. `nix-session` builds a flake package once and keeps its programs on PATH in every terminal until reboot, without changing the dotfiles:

```bash
nix-session add                       # build the flake in this folder
nix-session add .#myapp -L            # a specific package, extra args go to nix build
nix-session add github:owner/repo     # any flake ref
nix-session list
nix-session remove .                  # by flake ref, or by the key from list
nix-session clear
```

It lives in `$XDG_RUNTIME_DIR/nix-session` (a tmpfs), so a reboot or full logout clears it, and the next GC can remove the build. Run `add` again after changing the code to rebuild. Its programs come before installed ones on PATH.
