{ lib }:

let
  # Returns { system; home; } module lists. A dir with default.nix yields only
  # that file; files/ and dot dirs are skipped; home/ paths and home.nix are HM.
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

  # Laptop if a BAT*/CMB* power supply exists. Matched by name: Nix can list
  # sysfs but not read its files. Peripheral batteries don't match.
  hasBattery = root:
    let dir = "${root}/sys/class/power_supply"; in
    builtins.pathExists dir
    && builtins.any (name: builtins.match "(BAT|CMB).*" name != null)
      (builtins.attrNames (builtins.readDir dir));

  # GPU vendors from kernel drivers with a bound PCI device (Nix can list
  # sysfs dirs but not read attribute files).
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

  # Needs --impure; pure eval reports a desktop without a GPU.
  isLaptop = !lib.inPureEvalMode && hasBattery "";
  gpu = if lib.inPureEvalMode then [ ] else detectGpu "";

  # The `host` module argument (internal/modules/args.nix).
  hostFacts = cfg: {
    inherit (cfg) desktop;
    isStilra = cfg.desktop == "stilra";
    isPlasma = cfg.desktop == "plasma";
    isCosmic = cfg.desktop == "cosmic";
    isLaptop = cfg.hardware.formFactor == "laptop";
    gpu = cfg.hardware.gpu;
    # null: the desktop's default.
    scale = cfg.display.scale;
  };

  # Command line of a dotfiles.autostart entry.
  autostartCommand = host: app:
    app.exec
    + lib.optionalString (app.minimizedFlag != null && !host.isStilra) " ${app.minimizedFlag}"
    + lib.optionalString app.discardOutput " >/dev/null 2>&1";

  peripherals = import ./peripherals.nix;

  # First candidate dir whose flake.nix equals `flakeNix`, else `fallback`.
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
  # Every module of this repo: modules/ (what the system does) and
  # internal/modules/ (the plumbing).
  modules =
    let
      public = importModules ../../modules;
      internal = importModules ../modules;
    in
    {
      system = public.system ++ internal.system;
      home = public.home ++ internal.home;
    };

  inherit importModules hasBattery isLaptop gpu hostFacts autostartCommand peripherals findCheckout;

  theme = import ./theme.nix { inherit lib; };
}
