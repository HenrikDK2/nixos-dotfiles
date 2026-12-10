# NixOS dotfiles

NixOS setup with the Stilra desktop, tuned for gaming, with GameBoost, an automatic performance mode for games.

## Install

On a fresh NixOS install (it keeps using `/etc/nixos/hardware-configuration.nix`):

```bash
nix-shell -p git --run "git clone https://github.com/HenrikDK2/nixos-dotfiles $HOME/nixos"
sudo NIX_CONFIG="experimental-features = nix-command flakes" nixos-rebuild boot --impure --flake ~/nixos#nixos
reboot
```

Later changes are applied with `nix-switch`. The system also upgrades itself once a day, never while a game is running.

## Users and profiles

Users are defined at the top of `configuration.nix`. To add one, copy the `henrik` block under another name:

```nix
users.anna = {
  profile = "plasma";
  initialPassword = "1234";
  groups = [ "networkmanager" ];
  git = { name = "Anna"; email = "anna@example.com"; };
};
```

`profile` is the desktop and home setup: a folder in `home/profiles/` (`stilra`, `plasma` or `cosmic`). Every user also gets `home/default.nix`, which loads all of `home/programs/`. Run `nix-switch` and reboot.

A profile has two files: `system.nix` (NixOS side: login manager, desktop services) and `default.nix` (Home Manager side: settings, autostart apps, cursor). To make a new profile, copy `home/profiles/cosmic/` to `home/profiles/<name>/`, edit both files, and set `profile = "<name>"`. Users with different profiles load every profile's `system.nix`, and two login managers conflict, so keep one desktop per machine.

The GPU (AMD, x86-64-v3 Mesa) and hostname are plain values in `system/hardware/gpu.nix` and `system/core/network.nix`.

## Layout

```
flake.nix           inputs and the nixosConfigurations.nixos entry
configuration.nix   the users, imports system/, sets up Home Manager for each user
lib/import-all.nix  importAll: every module under a folder, so nothing is listed by hand
system/             machine-wide, imported with importAll
  core/             boot, nix, locale, users, shell, network, memory, sysctl
  hardware/         gpu, audio, udev
  services/         GameBoost, automatic updates, scheduled maintenance
  programs/         system-wide programs: gaming (Steam and Proton), nix-session
  desktop.nix       what every desktop profile gets
home/               everything for the user
  default.nix       what every user gets; imports programs/ with importAll
  programs/         one entry per program: firefox, git, steam, thunderbird, ...
  profiles/         stilra/, plasma/, cosmic/
  assets/           wallpapers
tests/              fingerprint.nix, diff.py, gameboost-vm.nix
```

`importAll` takes a folder's `.nix` files, and for a subfolder with a `default.nix` only that file, which imports the folder's own extras. `files/` and dot folders are skipped.

## Testing a change

`tests/fingerprint.nix` evaluates the system into an order-independent summary, and `tests/diff.py` compares two of them. Run from the repository root, and `git add` new files first:

```bash
nix eval --impure --json --expr 'import ./tests/fingerprint.nix { }' > /tmp/before.json
# ...make the change, git add -A...
nix eval --impure --json --expr 'import ./tests/fingerprint.nix { }' > /tmp/after.json
python3 tests/diff.py /tmp/before.json /tmp/after.json
```

No output means nothing changed.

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
