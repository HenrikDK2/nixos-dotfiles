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

  # Neither this machine nor settings.nix decides anything: every case states
  # its hardware and starts from one test user with every bundle.
  tester = {
    initialPassword = "test";
    groups = [ "wheel" ];
    git = { name = "Tester"; email = "tester@example.org"; };
    bundles = [ "gaming" "development" "media" "communication" "downloads" ];
  };
  machineWith = users: gpu: formFactor: {
    dotfiles.hardware.gpu = mkForce gpu;
    dotfiles.hardware.formFactor = mkForce formFactor;
    dotfiles.users = mkForce users;
  };
  machine = machineWith { inherit tester; };
  desktopAmd = machine [ "amd" ] "desktop";
  amdWith = users: machineWith users [ "amd" ] "desktop";

  eval = modules: (base.extendModules { inherit modules; }).config;

  pkgNames = ps: map (p: p.pname or p.name or "") ps;
  hasPkg = name: ps: elem name (pkgNames ps);
  hm = cfg: user: cfg.home-manager.users.${user};
  homeFiles = cfg: user: attrNames (hm cfg user).home.file
    ++ map (n: ".config/" + n) (attrNames (hm cfg user).xdg.configFile);
  hasFile = pred: cfg: user: any pred (homeFiles cfg user);
  autostart = cfg: user: key: hasFile (f: f == ".config/autostart/${key}.desktop") cfg user;
  userUnit = cfg: user: name: (hm cfg user).systemd.user.services ? ${name};
  gbEnv = cfg: name: cfg.systemd.services.gameboost.environment.${name} or "";
  gbExec = cfg: toString cfg.systemd.services.gameboost.serviceConfig.ExecStart;

  # Each case: the settings it applies and named checks on the result.
  all = {
    plasma = {
      modules = [ desktopAmd { dotfiles.desktop = mkForce "plasma"; } ];
      checks = cfg: {
        plasma6 = cfg.services.desktopManager.plasma6.enable;
        no-cosmic = !cfg.services.desktopManager.cosmic.enable;
        no-stilra = !cfg.programs.stilra.enable && !(hm cfg "tester").programs.stilra.enable;
        plasma-manager = (hm cfg "tester").programs.plasma.enable;
        konsole-files = hasFile (hasInfix "konsole") cfg "tester";
        display-fit = userUnit cfg "tester" "display-fit";
        xwayland-scale-kept = (hm cfg "tester").home.activation ? display-fit-xwayland-scale;
        proton-low-latency = cfg.environment.sessionVariables ? PROTON_DXVK_LOWLATENCY;
        no-bluetooth = !cfg.hardware.bluetooth.enable;
        steam-autostart = autostart cfg "tester" "steam";
        thunderbird-autostart = autostart cfg "tester" "thunderbird";
        gaming-32bit = cfg.hardware.graphics.enable32Bit;
        lact = cfg.services.lact.enable;
        amd-audio-off = elem "amdgpu.audio=0" cfg.boot.kernelParams;
        no-gpu-warning = !any (hasInfix "no GPU driver") cfg.warnings;
        gameboost-desktop = gbEnv cfg "GAMEBOOST_DESKTOP" == "plasma";
        gameboost-pmqos = gbEnv cfg "GAMEBOOST_PMQOS" == (if cfg.latency.gamePmQos.enable then "1" else "0");
        gameboost-direct-exec = hasInfix "gameboostd" (gbExec cfg) && hasInfix "reaper SteamLaunch" (gbExec cfg);
        gameboost-patterns-checked = any (d: (d.name or "") == "gameboost-patterns-check") cfg.system.checks;
        gameboost-hold-part-of = elem "gameboost.service" cfg.systemd.services.gameboost-hold.partOf;
        gameboost-no-conflicts = !any (hasInfix "GameBoost:") cfg.warnings;
        # exit.sh's deadline and kill escalation fit in the stop timeout; its
        # records survive a restart; the crash path resets its priority.
        gameboost-stop = let sc = cfg.systemd.services.gameboost.serviceConfig; in
          sc.TimeoutStopSec == "15s" && sc.RuntimeDirectoryPreserve == "yes"
          && hasInfix "gameboostd -R " sc.ExecStopPost && !(sc ? CPUWeight) && !(sc ? IOWeight);
        gameboost-resume = elem "suspend.target" cfg.systemd.services.gameboost-resume.wantedBy;
        gameboost-ac = hasInfix "SIGUSR2" cfg.systemd.services.gameboost-ac.serviceConfig.ExecStart
          && hasInfix "gameboost-ac.service" cfg.services.udev.extraRules;
        gameboost-hold-released = cfg.systemd.services.gameboost-hold.serviceConfig.SuccessExitStatus == "3";
        # Game mode's targets; printing follows the idle one, which only
        # gameboost.service starts (a switch must not pull it in mid-game).
        gameboost-targets = elem "gameboost-idle.target" cfg.systemd.targets.gameboost-game.conflicts
          && cfg.systemd.targets.gameboost-idle.wantedBy == [ ]
          && hasInfix "gameboost-idle.target" cfg.systemd.services.gameboost.serviceConfig.ExecStartPre
          && (!cfg.services.printing.enable
              || (elem "gameboost-idle.target" cfg.systemd.sockets.cups.partOf
                  && cfg.systemd.sockets.cups.wantedBy == [ "gameboost-idle.target" ]));
        # Nix builds in a top-level slice GameBoost can demote.
        gameboost-builds-slice = cfg.systemd.services.nix-daemon.serviceConfig.Slice == "builds.slice";
        gameboost-inhibit = cfg.systemd.services."gameboost-inhibit@".serviceConfig.User == "%i"
          && elem "gameboost.service" cfg.systemd.services."gameboost-inhibit@".partOf;
        no-gamemode = !cfg.programs.gamemode.enable;
      };
    };

    cosmic = {
      modules = [ desktopAmd { dotfiles.desktop = mkForce "cosmic"; } ];
      checks = cfg: {
        cosmic = cfg.services.desktopManager.cosmic.enable;
        greeter = cfg.services.displayManager.cosmic-greeter.enable;
        no-plasma6 = !cfg.services.desktopManager.plasma6.enable;
        no-stilra = !cfg.programs.stilra.enable && !(hm cfg "tester").programs.stilra.enable;
        no-lightdm = !cfg.services.xserver.displayManager.lightdm.enable;
        no-system76-scheduler = !cfg.services.system76-scheduler.enable;
        no-plasma-manager = !(hm cfg "tester").programs.plasma.enable;
        no-konsole-files = !hasFile (hasInfix "konsole") cfg "tester";
        no-display-fit = !userUnit cfg "tester" "display-fit";
        power-profiles = cfg.services.power-profiles-daemon.enable;
        upower = cfg.services.upower.enable;
        fwupd = cfg.services.fwupd.enable;
        gameboost-desktop = (cfg.systemd.services.gameboost.environment.GAMEBOOST_DESKTOP or "") == "cosmic";
        steam-autostart = autostart cfg "tester" "steam";
        no-bluetooth = !cfg.hardware.bluetooth.enable;
        no-system76-power = !cfg.hardware.system76.power-daemon.enable;
      };
    };

    stilra = {
      modules = [ desktopAmd { dotfiles.desktop = mkForce "stilra"; } ];
      checks = cfg: {
        stilra = cfg.programs.stilra.enable && (hm cfg "tester").programs.stilra.enable;
        components = lib.all (enabled: enabled)
          (attrValues cfg.programs.stilra.components ++ attrValues (hm cfg "tester").programs.stilra.components);
        home-config = (hm cfg "tester").xdg.configFile ? "stilra/config.managed";
        greeter = cfg.services.stilra.greeter.enable && cfg.services.greetd.enable
          && !cfg.services.displayManager.sddm.enable;
        default-session = cfg.services.displayManager.defaultSession == "stilra";
        stilra-session = elem "stilra" cfg.services.displayManager.sessionData.sessionNames;
        no-plasma = !cfg.services.desktopManager.plasma6.enable
          && !elem "plasma" cfg.services.displayManager.sessionData.sessionNames;
        no-cosmic = !cfg.services.desktopManager.cosmic.enable && !cfg.services.displayManager.cosmic-greeter.enable;
        no-plasma-greeter = !cfg.services.displayManager.plasma-login-manager.enable;
        no-lightdm = !cfg.services.xserver.displayManager.lightdm.enable;
        no-plasma-manager = !(hm cfg "tester").programs.plasma.enable;
        portals = hasPkg "wm-portal" cfg.xdg.portal.configPackages
          && !hasPkg "plasma-workspace" cfg.xdg.portal.configPackages;
        power-profiles = cfg.services.power-profiles-daemon.enable;
        upower = cfg.services.upower.enable;
        fwupd = cfg.services.fwupd.enable;
        gameboost-desktop = gbEnv cfg "GAMEBOOST_DESKTOP" == "stilra";
        steam-autostart = (hm cfg "tester").programs.stilra.settings ? "app steam"
          && autostart cfg "tester" "steam";
      };
    };

    no-bundles = {
      modules = [ (amdWith { tester = tester // { bundles = [ ]; }; }) ];
      checks = cfg: {
        no-features = !any (f: f.enable) (attrValues cfg.dotfiles.features);
        no-steam = !hasPkg "steam" (hm cfg "tester").home.packages;
        no-thunderbird = !(hm cfg "tester").programs.thunderbird.enable;
        no-autostart = !any (k: autostart cfg "tester" k) [ "steam" "discord" "thunderbird" ];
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
        (amdWith {
          inherit tester;
          alice = {
            initialPassword = "changeme";
            git = { name = "Alice"; email = "alice@example.org"; };
            bundles = [ "media" ];
          };
        })
      ];
      checks = cfg: {
        account = cfg.users.users.alice.isNormalUser;
        home-manager = cfg.home-manager.users ? alice;
        exec-condition = cfg.systemd.services ? "home-manager-alice";
        git-own = (hm cfg "alice").programs.git.settings.user.email or (hm cfg "alice").programs.git.userEmail or null == "alice@example.org";
        git-tester-unchanged = (hm cfg "tester").programs.git.settings.user.name or (hm cfg "tester").programs.git.userName or null == "Tester";
        alice-no-steam = !autostart cfg "alice" "steam";
        alice-no-thunderbird = !(hm cfg "alice").programs.thunderbird.enable;
        tester-steam = autostart cfg "tester" "steam";
        gaming-still-on = cfg.dotfiles.features.gaming.enable;
      };
    };

    laptop-nvidia = {
      modules = [ (machine [ "nvidia" ] "laptop") ];
      checks = cfg: {
        driver = elem "nvidia" cfg.services.xserver.videoDrivers;
        msi = elem "nvidia.NVreg_EnableMSI=1" cfg.boot.kernelParams;
        open-module = cfg.hardware.nvidia.open == true;
        no-amd = !elem "amdgpu.msi=1" cfg.boot.kernelParams;
        lact = cfg.services.lact.enable;
        gameboost-pmqos = gbEnv cfg "GAMEBOOST_PMQOS" == (if cfg.latency.gamePmQos.enable then "1" else "0");
      };
    };

    # Stilra starts every app on battery, so the AC-only drop-ins are checked
    # on Plasma.
    laptop-plasma = {
      modules = [ (machine [ "intel" ] "laptop") { dotfiles.desktop = mkForce "plasma"; } ];
      checks = cfg: {
        ac-only-autostart = hasFile (hasInfix "ac.conf") cfg "tester";
      };
    };

    nvidia-legacy = {
      modules = [ (machine [ "nvidia" ] "desktop") { dotfiles.hardware.nvidiaLegacy = true; } ];
      checks = cfg: {
        closed-module = cfg.hardware.nvidia.open == false;
        legacy-driver = lib.hasPrefix "580." cfg.hardware.nvidia.package.version;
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

    gameboost-conflict = {
      modules = [ desktopAmd { programs.gamemode.enable = true; } ];
      checks = cfg: {
        warns = any (hasInfix "GameBoost: programs.gamemode.enable") cfg.warnings;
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

  # flakeDir only accepts a checkout of this flake (lib findCheckout).
  helpers = import ../lib { inherit lib; };
  repo = toString ./..;
  find = candidates: helpers.findCheckout {
    flakeNix = ./../flake.nix;
    inherit candidates;
    fallback = "fallback";
  };
  checkout = {
    finds-this-checkout = find [ repo ] == repo;
    skips-missing-and-empty = find [ "" "/nonexistent" repo ] == repo;
    skips-other-flake = find [ (toString flake.inputs.nixpkgs.outPath) repo ] == repo;
    falls-back = find [ "/tmp" ] == "fallback";
  };

  # A misspelt bundle must stop the build, not be ignored.
  # (The list is lazy: deepSeq forces the elements, where the check happens.)
  typo = let
    bundles = (eval [ (amdWith { tester = tester // { bundles = [ "gamng" ]; }; }) ])
      .dotfiles.users.tester.bundles;
  in (builtins.tryEval (builtins.deepSeq bundles bundles)).success;
in
lib.mapAttrs run selected
// lib.optionalAttrs (cases == null) {
  misspelt-bundle.rejected = !typo;
  flake-checkout.failed = attrNames (lib.filterAttrs (_: ok: !ok) checkout);
}
