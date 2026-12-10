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
        # Prints the file $1 as JSON. pyjson5 starts Python (about 57 ms) and
        # runs three times per activation, but after the first merge
        # settings.json is plain JSON, which jaq reads in a few ms. jaq is used
        # only where the merge then gets exactly what pyjson5 would give it;
        # everything else goes to pyjson5, so its failures and messages stay.
        # Left to pyjson5: non-ASCII bytes (jaq turns invalid UTF-8 into
        # U+FFFD), JSON5, literals jaq accepts or spells differently (01, +1,
        # NaN; it keeps float spellings like 1.50 or 1e2 where pyjson5 writes
        # 1.5 and 100.0), nesting past 16 levels (pyjson5 runs out of
        # recursion at about 44), NUL or VT in strings (written as JSON5
        # escapes the merge rejects). The content goes to jaq through a pipe,
        # never its command line: /proc/PID/cmdline is world-readable and
        # settings.json can hold tokens.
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
  };
}
