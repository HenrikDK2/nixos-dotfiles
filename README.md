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

The user (`henrik`), git identity, GPU (AMD, x86-64-v3 Mesa) and hostname are plain values in `modules/users.nix`, `home/git.nix` and `modules/gpu.nix`. Change them there.

## Layout

```
flake.nix           inputs and the nixosConfigurations.nixos entry
configuration.nix   imports every module in modules/, sets up Home Manager
modules/            NixOS: boot, audio, network, gpu, desktop, stilra, users, ...
  performance/      sysctl, swap, kernel and latency tuning
  services/         GameBoost, automatic updates, scheduled maintenance
home/               Home Manager for henrik: stilra.nix, firefox, git, gaming/, media/, ...
wallpapers/         the Stilra wallpaper folder
docs/               notes on latency, resources and GameBoost
tests/              fingerprint.nix, diff.py, gameboost-vm.nix
```

KDE Plasma and COSMIC are no longer part of this config; they are in the git history before the "Simplify" commit.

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
