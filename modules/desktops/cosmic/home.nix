{ lib, osConfig, ... }:

# Per-user COSMIC configuration. Panels, shortcuts and the theme are left to
# COSMIC Settings for now: COSMIC keeps them in ~/.config/cosmic as one RON
# file per key, and cosmic-manager (the Home Manager module for them) is not
# used, so nothing here overwrites what is set in the GUI. The desktop-neutral
# parts (cursor, autostart entries) come from desktops/common.
lib.mkIf (osConfig.dotfiles.desktop == "cosmic") { }
