{ host, lib, ... }:

# Per-user COSMIC config: empty, as panels, shortcuts and theme are left to COSMIC
# Settings (no cosmic-manager). Shared parts come from desktops/common.
lib.mkIf host.isCosmic { }
