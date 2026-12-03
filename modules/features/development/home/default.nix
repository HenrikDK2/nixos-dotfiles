{ config, lib, pkgs, ... }:

{
  config = lib.mkIf (lib.elem "development" config.dotfiles.bundles) {
    home.packages = with pkgs; [
      zed-editor
      nodejs_latest

      (python3.withPackages (python-pkgs: with python-pkgs; [
          numpy
      ]))
    ];

    # Zed settings, merged into the mutable settings.json at activation (keys
    # set here win; other settings set in Zed are kept, but comments and
    # formatting in settings.json are not). This is the merge that
    # programs.zed-editor.userSettings does, but that module reads settings.json
    # with a json5 build that isn't on cache.nixos.org; the cached json5 package
    # ships the same pyjson5 reader. A settings.json that doesn't parse (say,
    # mid-edit) is left alone with a warning instead of failing the activation.
    home.activation.zedSettings =
      let
        path = "${config.xdg.configHome}/zed/settings.json";
        reader = "${lib.getExe' pkgs.python3Packages.json5 "pyjson5"} --as-json";
      in
      lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        if [ -s ${lib.escapeShellArg path} ] && ! ${reader} ${lib.escapeShellArg path} >/dev/null 2>&1; then
          warnEcho "Zed settings.json does not parse; Nix settings not merged this time."
        else
          ${lib.hm.generators.mkImpureConfigMerger {
            inherit pkgs path reader;
            format = "json";
            empty = "{}";
            jqOperation = "$dynamic * $static";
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
          }}
        fi
      '';
  };
}
