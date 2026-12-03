# Evaluates the configuration under other settings than this machine's and
# checks what each one switches on or off: the other desktop, a user with no
# bundles, a second user, other GPUs and a laptop, and a misspelt bundle.
#
#   nix eval --impure --json --expr 'import ./tests/matrix.nix { }'
#
# Prints, per case, the checks that failed (an empty list when all pass) and
# whether the whole system still evaluates. Run from the repository root,
# after `git add` of new files. `cases = [ "cosmic" ]` runs only some.
{ flake ? builtins.getFlake (toString ./..)
, cases ? null
}:

let
  base = flake.nixosConfigurations.nixos;
  lib = base.pkgs.lib;
  inherit (lib) mkForce elem any hasInfix attrNames attrValues;

  # The machine this runs on decides nothing: every case states its hardware.
  machine = gpu: formFactor: {
    dotfiles.hardware.gpu = mkForce gpu;
    dotfiles.hardware.formFactor = mkForce formFactor;
  };
  desktopAmd = machine [ "amd" ] "desktop";

  eval = modules: (base.extendModules { inherit modules; }).config;

  pkgNames = ps: map (p: p.pname or p.name or "") ps;
  hasPkg = name: ps: elem name (pkgNames ps);
  hm = cfg: user: cfg.home-manager.users.${user};
  homeFiles = cfg: user: attrNames (hm cfg user).home.file
    ++ map (n: ".config/" + n) (attrNames (hm cfg user).xdg.configFile);
  hasFile = pred: cfg: user: any pred (homeFiles cfg user);
  autostart = cfg: user: key: hasFile (f: f == ".config/autostart/${key}.desktop") cfg user;
  userUnit = cfg: user: name: (hm cfg user).systemd.user.services ? ${name};

  # Each case: the settings it applies and named checks on the result.
  all = {
    plasma = {
      modules = [ desktopAmd ];
      checks = cfg: {
        plasma6 = cfg.services.desktopManager.plasma6.enable;
        no-cosmic = !cfg.services.desktopManager.cosmic.enable;
        plasma-manager = (hm cfg "henrik").programs.plasma.enable;
        konsole-files = hasFile (hasInfix "konsole") cfg "henrik";
        display-fit = userUnit cfg "henrik" "display-fit";
        xwayland-scale-kept = (hm cfg "henrik").home.activation ? display-fit-xwayland-scale;
        proton-low-latency = cfg.environment.sessionVariables ? PROTON_DXVK_LOWLATENCY;
        no-bluetooth = !cfg.hardware.bluetooth.enable;
        steam-autostart = autostart cfg "henrik" "steam";
        thunderbird-autostart = autostart cfg "henrik" "thunderbird";
        gaming-32bit = cfg.hardware.graphics.enable32Bit;
        lact = cfg.services.lact.enable;
        amd-audio-off = elem "amdgpu.audio=0" cfg.boot.kernelParams;
        no-gpu-warning = !any (hasInfix "no GPU driver") cfg.warnings;
      };
    };

    cosmic = {
      modules = [ desktopAmd { dotfiles.desktop = mkForce "cosmic"; } ];
      checks = cfg: {
        cosmic = cfg.services.desktopManager.cosmic.enable;
        greeter = cfg.services.displayManager.cosmic-greeter.enable;
        no-plasma6 = !cfg.services.desktopManager.plasma6.enable;
        no-lightdm = !cfg.services.xserver.displayManager.lightdm.enable;
        no-system76-scheduler = !cfg.services.system76-scheduler.enable;
        no-plasma-manager = !(hm cfg "henrik").programs.plasma.enable;
        no-konsole-files = !hasFile (hasInfix "konsole") cfg "henrik";
        no-display-fit = !userUnit cfg "henrik" "display-fit";
        power-profiles = cfg.services.power-profiles-daemon.enable;
        upower = cfg.services.upower.enable;
        fwupd = cfg.services.fwupd.enable;
        gameboost-desktop = (cfg.systemd.services.gameboost.environment.GAMEBOOST_DESKTOP or "") == "cosmic";
        steam-autostart = autostart cfg "henrik" "steam";
        no-bluetooth = !cfg.hardware.bluetooth.enable;
        no-system76-power = !cfg.hardware.system76.power-daemon.enable;
      };
    };

    no-bundles = {
      modules = [ desktopAmd { dotfiles.users.henrik.bundles = mkForce [ ]; } ];
      checks = cfg: {
        no-features = !any (f: f.enable) (attrValues cfg.dotfiles.features);
        no-steam = !hasPkg "steam" (hm cfg "henrik").home.packages;
        no-thunderbird = !(hm cfg "henrik").programs.thunderbird.enable;
        no-autostart = !any (k: autostart cfg "henrik" k) [ "steam" "discord" "thunderbird" ];
        no-32bit-alsa = !cfg.services.pipewire.alsa.support32Bit;
        no-ntsync = !elem "ntsync" cfg.boot.kernelModules;
        no-proton-env = !any (lib.hasPrefix "PROTON_") (attrNames cfg.environment.sessionVariables);
        gc-timer = cfg.nix.gc.automatic;
        optimise-after-gc = any (hasInfix "nix-optimise") cfg.systemd.services.nix-gc.serviceConfig.ExecStartPost;
        fwupd = cfg.services.fwupd.enable;
      };
    };

    second-user = {
      modules = [
        desktopAmd
        {
          dotfiles.users.alice = {
            initialPassword = "changeme";
            git = { name = "Alice"; email = "alice@example.org"; };
            bundles = [ "media" ];
          };
        }
      ];
      checks = cfg: {
        account = cfg.users.users.alice.isNormalUser;
        home-manager = cfg.home-manager.users ? alice;
        exec-condition = cfg.systemd.services ? "home-manager-alice";
        git-own = (hm cfg "alice").programs.git.settings.user.email or (hm cfg "alice").programs.git.userEmail or null == "alice@example.org";
        git-henrik-unchanged = (hm cfg "henrik").programs.git.settings.user.name or (hm cfg "henrik").programs.git.userName or null == "HenrikDK2";
        alice-no-steam = !autostart cfg "alice" "steam";
        alice-no-thunderbird = !(hm cfg "alice").programs.thunderbird.enable;
        henrik-steam = autostart cfg "henrik" "steam";
        gaming-still-on = cfg.dotfiles.features.gaming.enable;
      };
    };

    laptop-nvidia = {
      modules = [ (machine [ "nvidia" ] "laptop") ];
      checks = cfg: {
        driver = elem "nvidia" cfg.services.xserver.videoDrivers;
        msi = elem "nvidia.NVreg_EnableMSI=1" cfg.boot.kernelParams;
        no-amd = !elem "amdgpu.msi=1" cfg.boot.kernelParams;
        lact = cfg.services.lact.enable;
        ac-only-autostart = hasFile (hasInfix "ac.conf") cfg "henrik";
      };
    };

    intel = {
      modules = [ (machine [ "intel" ] "desktop") ];
      checks = cfg: {
        media-driver = hasPkg "intel-media-driver" cfg.hardware.graphics.extraPackages;
        no-lact = !cfg.services.lact.enable;
        no-nvidia = !elem "nvidia" cfg.services.xserver.videoDrivers;
        no-amd-audio-param = !elem "amdgpu.audio=0" cfg.boot.kernelParams;
      };
    };

    no-gpu = {
      modules = [ (machine [ ] "desktop") ];
      checks = cfg: {
        warning = any (hasInfix "no GPU driver") cfg.warnings;
        graphics = cfg.hardware.graphics.enable;
        no-lact = !cfg.services.lact.enable;
      };
    };
  };

  run = name: case:
    let
      cfg = eval case.modules;
      results = case.checks cfg;
      tried = lib.mapAttrs (_: v: builtins.tryEval v) results;
    in
    {
      failed = attrNames (lib.filterAttrs (_: r: !(r.success && r.value == true)) tried);
      evaluates = (builtins.tryEval cfg.system.build.toplevel.drvPath).success;
    };

  selected = if cases == null then all else lib.getAttrs cases all;

  # A misspelt bundle must stop the build, not be ignored.
  # (The list is lazy: deepSeq forces the elements, where the check happens.)
  typo = let
    bundles = (eval [ desktopAmd { dotfiles.users.henrik.bundles = mkForce [ "gamng" ]; } ])
      .dotfiles.users.henrik.bundles;
  in (builtins.tryEval (builtins.deepSeq bundles bundles)).success;
in
lib.mapAttrs run selected
// lib.optionalAttrs (cases == null) { misspelt-bundle.rejected = !typo; }
