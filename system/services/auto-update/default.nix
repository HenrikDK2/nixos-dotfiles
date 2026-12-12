{ config, lib, pkgs, inputs, ... }:

let
  flakeUser = "henrik";
  flakeDir = "${config.users.users.${flakeUser}.home}/nixos";

  stamp = "/var/lib/generation-stamp";

  upgradeGate = pkgs.writeShellApplication {
    name = "nixos-upgrade-gate";
    bashOptions = [ ];
    runtimeInputs = [ pkgs.coreutils pkgs.diffutils config.nix.package pkgs.git pkgs.systemd pkgs.util-linux ];
    text = builtins.replaceStrings
      [ "@flakeDir@" "@flakeUser@" ]
      [ flakeDir flakeUser ]
      (builtins.readFile ./main.sh);
  };
in
{
  system.autoUpgrade = {
    enable = true;
    operation = "boot";
    flake = "${flakeDir}#nixos";
    allowReboot = false;
    upgrade = false;

    persistent = false;

    flags = [ "--impure" "--no-reexec" "-L" ];
  };

  systemd.services.nixos-upgrade.startAt = lib.mkForce [ ];
  systemd.timers.nixos-upgrade = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnBootSec = "10min";
  };

  systemd.services.nixos-upgrade = {
    path = [ config.nix.package pkgs.git pkgs.util-linux ];

    # Build as the repository owner, then register the already-built closure
    # as root. The temporary out-link keeps it alive until boot registration.
    script = lib.mkForce ''
      build_dir="$(runuser -u ${lib.escapeShellArg flakeUser} -- mktemp -d)"
      trap 'runuser -u ${lib.escapeShellArg flakeUser} -- rm -rf -- "$build_dir"' EXIT

      runuser -u ${lib.escapeShellArg flakeUser} -- nix build \
        --impure --refresh -L \
        --out-link "$build_dir/result" \
        "${flakeDir}#nixosConfigurations.nixos.config.system.build.toplevel"

      system="$(runuser -u ${lib.escapeShellArg flakeUser} -- readlink -f -- "$build_dir/result")"
      ${lib.getExe config.system.build.nixos-rebuild} boot --no-reexec --store-path "$system"
    '';

    serviceConfig = {
      Slice = "background.slice";
      IOSchedulingClass = "idle";

      ExecCondition = lib.getExe upgradeGate;
      Restart = "on-failure";
      RestartSec = "1h";
    };

    postStart = ''
      printf '%(%s)T\n' -1 > ${stamp}.tmp
      mv ${stamp}.tmp ${stamp}
      ${lib.getExe upgradeGate} schedule-next
      cp ${flakeDir}/flake.lock /var/lib/nixos-upgrade.lock.tmp && mv /var/lib/nixos-upgrade.lock.tmp /var/lib/nixos-upgrade.lock
    '';
  };
}
