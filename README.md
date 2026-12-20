# NixOS dotfiles

My daily NixOS setup, built around [Stilra](https://github.com/HenrikDK2/Stilra) and tuned for gaming. System settings and user configurations are managed together with Nix flakes and Home Manager.

## Features

- Stilra desktop by default, with KDE Plasma and COSMIC profiles available.
- CachyOS kernel, optimized x86-64-v3 packages and AMD graphics.
- GameBoost automatically prioritizes running games.
- Automatic system updates and maintenance, deferred while gaming.
- Parallel Nix builds that reserve two CPU threads for the desktop when possible.
- ZeroTier networking, SMB file sharing and temporary app installations.

## Getting started

This is a personal configuration for an x86-64-v3 machine with an AMD GPU and UEFI. Review the user accounts, hardware settings and hostname before installing on another computer.

On an existing NixOS installation, clone the repository:

```bash
nix-shell -p git --run "git clone https://github.com/HenrikDK2/nixos-dotfiles $HOME/nixos"
cd ~/nixos
```

Review these files before the first rebuild:

| File | What to change |
| --- | --- |
| [`configuration.nix`](configuration.nix) | `host`: hostname, main user, GPUs (`amd`, `intel`, `nvidia`), `desktop` or `laptop`, Bluetooth, display scale, build cores. Users, desktop profiles, initial passwords, Git identity, networking and shares |
| [`system/core/host.nix`](system/core/host.nix) | What each `host` option does |

Hardware-specific settings (AMD overclocking and LACT, the performance CPU governor, SATA link power, Bluetooth) follow `host`; [`hosts/example-laptop.nix`](hosts/example-laptop.nix) shows an Intel laptop. Every machine needs an x86-64-v3 CPU (Intel Haswell, AMD Zen 1 or newer); a switch refuses to run on older CPUs.

The flake uses the machine's existing `/etc/nixos/hardware-configuration.nix`. Replace the sample initial password with your own setup before deploying; don't commit real passwords to Git.

Build the system and reboot:

```bash
NIX_CONFIG="experimental-features = nix-command flakes" nixos-rebuild boot --sudo --impure --flake ~/nixos#nixos
sudo reboot
```

## Everyday use

Apply configuration changes as your normal user:

```bash
nix-switch
```

To pull changes from GitHub:

```bash
cd ~/nixos
git pull
nix-switch
```

To update flake dependencies manually:

```bash
cd ~/nixos
nix flake update
nix-switch
```

Automatic updates check for new dependencies roughly once a day and prepare a new boot generation without rebooting the machine. GameBoost defers updates while a game is running.

Switches should only download, never compile. `nix-cache-miss` summarizes missing packages. Use `nix-cache-miss --local --verbose` for the derivation paths and compiler inputs a switch would build locally. `nix-switch` warns about missing packages and automatic updates skip them. Mesa, the kernel and Stilra come from [nixos-x86-64-v3-repo](https://github.com/HenrikDK2/nixos-x86-64-v3-repo)'s Cachix cache; this repository's own builds (GameBoost, unrar, Steam, TIDAL and a few more, see [`system/core/cache.nix`](system/core/cache.nix)) are pushed by the "Cache packages" workflow after each push to `main`. Run `nix flake update nixos-x86-64-v3-repo` to pick up the promoted Stilra revision. For development, `nix-switch dev`, `nix-switch staging` and `nix-switch main` override that pin for one switch and may compile Stilra locally. The dotfiles workflow also caches the NixOS security wrapper for Stilra after a lock update reaches `main`. Discord and lsfg-vk may not be redistributed and are always built locally.

Nix uses automatic build parallelism with CPU and memory safeguards. Run `nix-limited budget` to see the current resource policy.

## Users and desktops

Each entry in [`configuration.nix`](configuration.nix) creates a system account and its Home Manager configuration.

```nix
accounts.anna = {
  profile = "stilra";
  groups = [ "networkmanager" "wheel" ];
  git = {
    name = "Anna";
    email = "anna@example.com";
  };
};
```

Choose one desktop profile per machine to avoid conflicting login managers:

| Profile | Desktop |
| --- | --- |
| `stilra` | Stilra (default) |
| `plasma` | KDE Plasma |
| `cosmic` | COSMIC |

Run `nix-switch` and reboot after changing the desktop. For a new account without an initial password, set its password with `sudo passwd anna` before logging in.

## Optional features

### ZeroTier

Add these settings to an existing account in `configuration.nix`, replacing the example network ID:

```nix
zerotier = {
  enable = true;
  networks = [ "0123456789abcdef" ];
};
```

Apply with `nix-switch` and authorize the machine in your ZeroTier controller if required. Check the connection with `sudo zerotier-cli listnetworks`.

ZeroTier is disabled by default for new accounts. Enabled accounts share one system-wide service and their network lists are combined. Removing a network from the configuration does not automatically leave it: remove the ID from all enabled accounts and use `sudo zerotier-cli leave <network-id>` while the service is still running.

### File sharing (SMB)

In Stilra, open **Files → Network** to browse shared folders on your LAN or ZeroTier network. You can also enter an address directly, such as `smb://nixos.local/henrik-shared`.

Enable the SMB server for this account in `configuration.nix` to turn on the SMB server. No `~/Shared` folder is created and no folders are published automatically.

```nix
accounts.henrik.smb.enable = true;
```

Run `nix-switch` to remove the old static export. The folder and its files stay in place. New connections to the old address will be interrupted until you share it again.

In Files, right-click a folder you want to share (for example `~/Shared`, if you create it) and choose **Share on network…**. To restore the previous access, use `henrik-shared` and give only `henrik` read and write access. Approve the change as an administrator. Keep your existing SMB password or set one in Files. Use **Manage sharing…** to change access or stop sharing.

| Client | Address |
| --- | --- |
| Linux | `smb://nixos.local/henrik-shared` |
| Windows | `\\nixos.local\henrik-shared` |

Use the machine's IP address if name discovery is unavailable. Over ZeroTier, use its ZeroTier IP and ensure both machines are authorized. Network browsing works even without hosting a share or enabling ZeroTier.

Shares require authentication; home directories and printers are not shared, and symlinks are not followed. Disabling a share leaves its files intact.

### Temporary apps (nix-session)

Install a flake package temporarily and make its commands available in every new terminal without changing the system configuration.

```bash
nix-session add                     # Current flake
nix-session add .#myapp -L          # Specific package
nix-session add github:owner/repo   # Remote flake
nix-session list
nix-session remove .
nix-session clear
```

Packages are removed from the session at reboot or full logout. Run `add` again to rebuild a package after editing its source. Temporary commands take precedence over installed ones.

### Downloaded Linux programs (nix-ld)

[`nix-ld`](system/programs/nix-ld.nix) lets compatible downloaded Linux executables run with common runtime libraries, without packaging them first. Log out and back in (or reboot) when enabling it for the first time.

If an executable needs another shared library, add the corresponding package to `programs.nix-ld.libraries` and run `nix-switch`. See the [NixOS guide to non-Nix executables](https://nix.dev/guides/faq#how-to-run-non-nix-executables) for more information.

## Repository structure

```text
configuration.nix   User accounts and profiles
flake.nix           Dependencies and system entry point
system/
  core/             Boot, Nix, shell, accounts and networking
  hardware/         Graphics, audio and device rules
  programs/         System-wide applications and utilities
  services/         GameBoost, updates, maintenance and SMB
  desktop.nix       Shared desktop settings
home/
  programs/         User applications and settings
  profiles/         Stilra, Plasma and COSMIC
  assets/           Wallpapers and other assets
lib/                Module discovery helper
```

Modules are discovered automatically by `lib/import-all.nix`. Add new Nix files under `system/` or `home/programs/` as needed, and track them with Git before rebuilding. Each desktop profile has a `system.nix` for system settings and a `default.nix` for Home Manager.
