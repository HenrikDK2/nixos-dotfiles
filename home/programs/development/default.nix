{ config, lib, pkgs, inputs, ... }:

{
  home.packages = with pkgs; [
    zed-editor
    nodejs_latest

    (python3.withPackages (python-pkgs: with python-pkgs; [
        numpy
    ]))
  ];

  # Zed settings, merged into the mutable settings.json at activation (keys
  # set here win; everything else set in Zed is kept). This is the merge that
  # programs.zed-editor.userSettings does, but that module reads settings.json
  # with a json5 build that isn't on cache.nixos.org; the cached json5 package
  # ships the same pyjson5 reader.
  home.activation.zedSettings = lib.hm.dag.entryAfter [ "linkGeneration" ] (
    lib.hm.generators.mkImpureConfigMerger {
      inherit pkgs;
      format = "json";
      empty = "{}";
      jqOperation = "$dynamic * $static";
      path = "${config.xdg.configHome}/zed/settings.json";
      reader = "${lib.getExe' pkgs.python3Packages.json5 "pyjson5"} --as-json";
      staticSettings = (pkgs.formats.json { }).generate "zed-user-settings" {
        telemetry = {
          diagnostics = false;
          metrics = false;
        };
        # No per-keystroke edit-prediction requests or AI panel.
        disable_ai = true;
        # Inline blame runs git blame per opened file and again after each
        # edit; it stays available as a command.
        git.inline_blame.enabled = false;
      };
    }
  );
}
