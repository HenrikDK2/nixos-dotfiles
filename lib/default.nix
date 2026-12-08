{ lib }:

let
  # Collects the modules under `dir`, split by the layer they belong to:
  #   { system = [ NixOS modules ]; home = [ Home Manager modules ]; }
  # - A directory with a default.nix contributes only that file; it imports
  #   its own siblings.
  # - files/ folders and dot folders hold data, not modules, and are skipped.
  # - A path with a `home` folder in it, or a file named home.nix, is a Home
  #   Manager module. Everything else is a NixOS module.
  importModules = root:
    let
      collect = dir: segments:
        let
          entries = builtins.readDir dir;
          isHome = lib.elem "home" segments;
        in
        if entries ? "default.nix" && segments != [ ] then
          [ { path = dir + "/default.nix"; home = isHome; } ]
        else
          lib.concatMap
            (name:
              let
                type = entries.${name};
                path = dir + "/${name}";
              in
              if type == "directory" then
                if name == "files" || lib.hasPrefix "." name then [ ]
                else collect path (segments ++ [ name ])
              else if type == "regular" && lib.hasSuffix ".nix" name then
                [ { inherit path; home = isHome || name == "home.nix"; } ]
              else
                [ ])
            (builtins.attrNames entries);

      found = collect root [ ];
    in
    {
      system = map (m: m.path) (lib.filter (m: !m.home) found);
      home = map (m: m.path) (lib.filter (m: m.home) found);
    };

  # A battery under /sys/class/power_supply means a laptop. Nix can list
  # sysfs but not read its attribute files, so this goes by name (BAT0,
  # BATT, CMB0, ...); peripherals' batteries (hidpp_battery_0,
  # ps-controller-battery-*) don't match. The GameBoost scripts' is_laptop
  # (session.sh) reads each supply's type and scope instead.
  hasBattery = root:
    let dir = "${root}/sys/class/power_supply"; in
    builtins.pathExists dir
    && builtins.any (name: builtins.match "(BAT|CMB).*" name != null)
      (builtins.attrNames (builtins.readDir dir));

  # GPU vendors, from the kernel drivers that have a PCI device bound. Nix
  # can't read sysfs attribute files (readFile stops with "unexpected
  # end-of-file"), but it can list directories. Only sees drivers that are
  # loaded, which a stock NixOS kernel does for every GPU (nouveau for
  # NVIDIA until the proprietary driver is set up).
  gpuDrivers = {
    amd = [ "amdgpu" "radeon" ];
    nvidia = [ "nvidia" "nouveau" ];
    intel = [ "i915" "xe" ];
  };

  driverBound = root: driver:
    let dir = "${root}/sys/bus/pci/drivers/${driver}"; in
    builtins.pathExists dir
    && builtins.any (lib.hasPrefix "0000:") (builtins.attrNames (builtins.readDir dir));

  detectGpu = root:
    lib.filter
      (vendor: builtins.any (driverBound root) gpuDrivers.${vendor})
      (builtins.attrNames gpuDrivers);

  # Checked on the machine being built (builds run with --impure). Pure
  # evaluation can't read /sys, so it reports a desktop without a GPU.
  isLaptop = !lib.inPureEvalMode && hasBattery "";
  gpu = if lib.inPureEvalMode then [ ] else detectGpu "";

  # The facts most modules branch on, read from the dotfiles.* options.
  # Every module gets them as its `host` argument (modules/internal/args.nix):
  #   lib.mkIf host.isStilra { ... }
  hostFacts = cfg: {
    inherit (cfg) desktop;
    isStilra = cfg.desktop == "stilra";
    isPlasma = cfg.desktop == "plasma";
    isCosmic = cfg.desktop == "cosmic";
    isLaptop = cfg.hardware.formFactor == "laptop";
    gpu = cfg.hardware.gpu;
    # The fixed display scale from settings.nix, or null for the desktop's own.
    scale = cfg.display.scale;
  };

  # The command line of a dotfiles.autostart entry on this desktop.
  autostartCommand = host: app:
    app.exec
    + lib.optionalString (app.minimizedFlag != null && !host.isStilra) " ${app.minimizedFlag}"
    + lib.optionalString app.discardOutput " >/dev/null 2>&1";

  # USB IDs of the keyboards and mice set up by name.
  peripherals = import ./peripherals.nix;

  # The first of `candidates` (directories) that is a checkout of this flake,
  # i.e. holds the same flake.nix as `flakeNix`, else `fallback`. Another
  # flake's directory, an empty string or a missing path never matches.
  findCheckout = { flakeNix, candidates, fallback }:
    if lib.inPureEvalMode then fallback
    else
      lib.findFirst
        (dir: dir != ""
          && builtins.pathExists (dir + "/flake.nix")
          && builtins.readFile (dir + "/flake.nix") == builtins.readFile flakeNix)
        fallback
        candidates;
in
{
  inherit importModules hasBattery isLaptop gpu hostFacts autostartCommand peripherals findCheckout;

  # Terminal colours from the shared theme (lib/theme.nix).
  theme = import ./theme.nix { inherit lib; };
}
