# Order-independent system fingerprint, to check a restructure changes nothing real
# (toplevel drvPath changes when list options merge in a different order).
#
#   nix eval --impure --json --expr 'import ./internal/tests/fingerprint.nix { }' > fp.json
#
# Run from the repo root after `git add` of new files. Hardware is pinned.
{ flake ? builtins.getFlake (toString ../..)
, modules ? [ ]
}:

let
  base = flake.nixosConfigurations.nixos;
  lib = base.pkgs.lib;

  pin = lib.optional (base.options ? dotfiles) {
    dotfiles.hardware.gpu = lib.mkForce [ "amd" ];
    dotfiles.hardware.formFactor = lib.mkForce "desktop";
  };

  sys = if pin == [ ] && modules == [ ] then base
    else base.extendModules { modules = pin ++ modules; };
  cfg = sys.config;

  drv = p: p.drvPath or (toString p);
  sortedDrvs = ps: lib.sort lib.lessThan (map drv ps);
  sortedLines = s: lib.sort lib.lessThan
    (lib.filter (l: l != "") (map lib.trim (lib.splitString "\n" s)));
  json = v: builtins.toJSON v;

  isHmUnit = n: lib.hasPrefix "home-manager-" n;
  units = us: lib.mapAttrs (_: u: drv u.unit)
    (lib.filterAttrs (n: _: !isHmUnit n) us);

  etcSkip = [ "systemd/system" "systemd/user" "udev/rules.d" ];
  etc = lib.mapAttrs (_: e: toString (e.source or ""))
    (lib.filterAttrs (n: e: e.enable && !(lib.elem n etcSkip)) cfg.environment.etc);

  hmUser = name: hm: {
    packages = sortedDrvs hm.home.packages;
    files = drv hm.home-files;
    activation = lib.mapAttrs (_: a: a.data)
      (removeAttrs hm.home.activation [ "installPackages" ]);
    userServices = json hm.systemd.user.services;
    sessionVariables = json hm.home.sessionVariables;
  };
in
{
  toplevel = drv cfg.system.build.toplevel;

  kernel = drv cfg.boot.kernelPackages.kernel;
  kernelParams = lib.sort lib.lessThan cfg.boot.kernelParams;
  kernelModules = lib.sort lib.lessThan cfg.boot.kernelModules;
  initrdModules = lib.sort lib.lessThan cfg.boot.initrd.kernelModules;
  blacklistedKernelModules = lib.sort lib.lessThan cfg.boot.blacklistedKernelModules;
  sysctl = json cfg.boot.kernel.sysctl;
  extraModprobeConfig = sortedLines cfg.boot.extraModprobeConfig;

  systemPackages = sortedDrvs cfg.environment.systemPackages;
  fonts = sortedDrvs cfg.fonts.packages;
  graphics = drv cfg.hardware.graphics.package;
  sessionVariables = json cfg.environment.sessionVariables;
  variables = json cfg.environment.variables;
  wrappers = lib.sort lib.lessThan (lib.attrNames cfg.security.wrappers);

  units = units cfg.systemd.units;
  userUnits = units cfg.systemd.user.units;
  etc = etc;
  udevRules = sortedLines cfg.services.udev.extraRules;
  udevPackages = sortedDrvs cfg.services.udev.packages;

  users = lib.mapAttrs (_: u: {
    inherit (u) isNormalUser initialPassword;
    extraGroups = lib.sort lib.lessThan u.extraGroups;
    shell = drv u.shell;
  }) (lib.filterAttrs (_: u: u.isNormalUser) cfg.users.users);

  home = lib.mapAttrs hmUser cfg.home-manager.users;
}
