{ config, lib, pkgs, ... }:

{
  home.packages = with pkgs; [
    zed-editor
    nodejs_latest
    gh

    (python3.withPackages (python-pkgs: with python-pkgs; [
        numpy
    ]))
  ];

  home.activation.zedSettings =
    let
      path = "${config.xdg.configHome}/zed/settings.json";
      reader = toString (pkgs.writeShellScript "zed-settings-reader" ''
        fast() {
          local LC_ALL=C s
          # Printable ASCII, tab, LF and CR only; at a NUL byte read stops
          # early and succeeds.
          ! IFS= read -r -d "" s 2>/dev/null <"$1" || return
          [[ $s != *[![:print:]$'\t\n\r']* ]] || return
          out=$(exec ${lib.getExe pkgs.jaq} -c -n --rawfile raw /dev/stdin '
            # Literals pyjson5 writes back with the same spelling; floats
            # in Python repr form (fixed notation, up to 15 digits).
            def plain:
              test("^(true|false|null|-?(0|[1-9][0-9]{0,14}))$")
              or (test("^-?(0|[1-9][0-9]{0,14})\\.(0|[0-9]*[1-9])$")
                and (test("^-?0\\.0000") | not)
                and (ltrimstr("-") | sub("\\."; "") | sub("^0+"; "") | length) <= 15);
            [$raw | fromjson]
            | if length != 1 then error("not one value") else .[0] end
            | if ([paths | length] | max // 0) > 15 then error("nested too deep")
              elif any(.. | strings, (objects | keys[]); test("[\\x00\\x0b]"))
              then error("NUL or VT in a string")
              elif any($raw | scan("\"(?:[^\"\\\\]|\\\\.)*\"|[^\\s\\[\\]{},:\"]+")
                  | select(startswith("\"") | not); plain | not)
              then error("literal pyjson5 would respell")
              else . end' 2>/dev/null < <(printf '%s' "$s"))
        }
        if fast "$1"; then
          printf '%s\n' "$out"
        else
          exec ${lib.getExe' pkgs.python3Packages.json5 "pyjson5"} --as-json "$1"
        fi
      '');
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
}
