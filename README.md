# NixOS dotfiles

NixOS setup with the Stilra desktop, tuned for gaming, with GameBoost, an automatic performance mode for games.

## Install

On a fresh NixOS install (it keeps using `/etc/nixos/hardware-configuration.nix`):

```bash
nix-shell -p git --run "git clone https://github.com/HenrikDK2/nixos-dotfiles $HOME/nixos"
NIX_CONFIG="experimental-features = nix-command flakes" nixos-rebuild boot --sudo --impure --flake ~/nixos#nixos
reboot
```

Later changes are applied with `nix-switch` (without sudo). The system also upgrades itself once a day, never while a game is running. Both paths access the Git checkout as its owner and elevate only the system deployment.

## Users and profiles

Users are defined in `configuration.nix`, one block each. The block creates the system account and the user's Home Manager setup:

```nix
accounts.anna = {
  profile = "plasma";
  initialPassword = "1234";
  groups = [ "networkmanager" ];
  git = { name = "Anna"; email = "anna@example.com"; };
};
```

`profile` is a folder in `home/profiles/`: `stilra`, `plasma` or `cosmic`. Run `nix-switch` and reboot. The profile's `system.nix` (login manager, desktop services) applies when a user has it; `default.nix` is that user's Home Manager side (settings, autostart apps, cursor). To make a new profile, copy `home/profiles/cosmic/`. Every user also gets `home/default.nix`, which loads all of `home/programs/`. Users on different desktops would load two login managers, which conflict, so keep one desktop per machine.

The GPU (AMD, x86-64-v3 Mesa) and hostname are plain values in `system/hardware/gpu.nix` and `system/core/network.nix`.

### ZeroTier

Each account can enable ZeroTier and choose one or more networks. Set the account's `zerotier` block in `configuration.nix`:

```nix
accounts.henrik = {
  # Keep the account's existing profile, groups, git settings, etc.
  zerotier = {
    enable = true;
    networks = [ "0123456789abcdef" ]; # Replace with your network ID.
  };
};
```

ZeroTier defaults to disabled, with no networks. Network IDs must contain exactly 16 hexadecimal characters; uppercase is accepted. Networks from enabled accounts are combined, lowercased and deduplicated. An enabled account with an empty list starts the service without requesting any networks. Disabled accounts contribute no networks.

Run `nix-switch` to apply the change, then authorize the machine in your ZeroTier network controller if the network is private. Check its status with `sudo zerotier-cli listnetworks`.

ZeroTier runs as one system service: these account settings select the machine's networks, and connectivity is available to all users regardless of who is logged in.

The NixOS service joins configured networks but does not automatically leave networks removed from the configuration. To leave a network, remove its ID from every enabled account, run `nix-switch`, then run `sudo zerotier-cli leave <network-id>` while the service is running. If this is the last enabled account, leave the networks before disabling ZeroTier; stopping the service retains its saved memberships.

## Layout

```
flake.nix           inputs and the nixosConfigurations.nixos entry
configuration.nix   the users, each with a profile; imports system/
lib/import-all.nix  importAll: every module under a folder, so nothing is listed by hand
system/             machine-wide, imported with importAll
  core/             boot, nix, locale, users, shell, network, memory, sysctl, accounts (users and Home Manager)
  hardware/         gpu, audio, udev
  services/         GameBoost, automatic updates, scheduled maintenance
  programs/         system-wide programs: gaming (Steam and Proton), nix-ld, nix-session
  desktop.nix       what every desktop profile gets
home/               everything for the user
  default.nix       what every user gets; imports programs/ with importAll
  programs/         one entry per program: firefox, git, steam, thunderbird, ...
  profiles/         stilra/, plasma/, cosmic/
  assets/           wallpapers
```

`importAll` takes a folder's `.nix` files, and for a subfolder with a `default.nix` only that file, which imports the folder's own extras. `files/` and dot folders are skipped.

## Downloaded Linux programs (nix-ld)

`system/programs/nix-ld.nix` enables the dynamic loader for downloaded native Linux
executables such as NVForever. It adds ALSA, Vulkan, Wayland and X11 runtime
libraries to the common libraries supplied by NixOS.

After pulling this configuration, apply it as your normal user:

```bash
nix-switch
```

When first enabling nix-ld, **log out of the desktop and log back in**, or reboot,
so the session receives `NIX_LD` and `NIX_LD_LIBRARY_PATH`. Then launch NVForever
from its unpacked directory:

```bash
cd ~/Downloads/NVForever/NVForever-v0.9.2-x86_64-unknown-linux-gnu
./nvforever.sh
```

If another downloaded program reports a missing shared library, add its Nixpkgs
package to `programs.nix-ld.libraries` in `system/programs/nix-ld.nix` and run
`nix-switch` again. Library additions take effect on rebuild; the logout is only
needed when first enabling nix-ld. See the [NixOS instructions for non-Nix
executables](https://nix.dev/guides/faq#how-to-run-non-nix-executables).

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
