{ lib }:

let
  # Makes every "/" in an ERE also match "\" (Wine rewrites argv to Windows paths),
  # without touching a "/" inside a bracket expression like "[^/ ]".
  slashTolerant = re:
    let
      step = st: c:
        if st.esc then st // { out = st.out + c; esc = false; prev = c; }
        else if st.cls != null then
          st // {
            out = st.out + c;
            cls = if st.prev == st.cls && c == "]" then null else st.cls;
            prev = c;
          }
        else if st.br then
          if st.first && c == "^" && !st.caret then st // { out = st.out + c; caret = true; prev = c; }
          else if st.first && c == "]" then st // { out = st.out + c; first = false; prev = c; }
          else if st.prev == "[" && !st.first && (c == ":" || c == "." || c == "=") then
            st // { out = st.out + c; cls = c; prev = c; }
          else if c == "]" then st // { out = st.out + (if st.slash then "\\]" else "]"); br = false; prev = c; }
          else if c == "/" then st // { out = st.out + c; first = false; slash = true; prev = c; }
          else st // { out = st.out + c; first = false; prev = c; }
        else if c == "\\" then st // { out = st.out + c; esc = true; prev = c; }
        else if c == "[" then st // { out = st.out + c; br = true; first = true; caret = false; slash = false; prev = c; }
        else if c == "/" then st // { out = st.out + "[/\\]"; prev = c; }
        else st // { out = st.out + c; prev = c; };
      init = { out = ""; esc = false; br = false; first = false; caret = false; slash = false; cls = null; prev = ""; };
    in
    (lib.foldl' step init (lib.stringToCharacters re)).out;

  join = list: lib.concatStringsSep "|" (map slashTolerant list);

  games = [
    "^[^ ]*/reaper SteamLaunch AppId=[0-9]+ --( |$)"

    # A bare Proton invocation is infrastructure, not a game launch.
    # Require a non-option Windows executable target after the verb.
    ".*/proton waitforexitandrun +\"?[^ -].*\\.([Ee][Xx][Ee])\"?( |$)"
    "minecraft.+\\.jar"
    "^[^ ]*/Games/.+\\.(AppImage|x86_64|i386)( |$)"
    "/steamapps/common/.+\\.(AppImage|x86_64|i386)"
    "Hytale/.*/(HytaleClient|HytaleServer\\.jar)"
    "^\"?[A-Za-z]:/.+\\.exe\"?( |$)"
    "ProjectZomboid64"
  ];

  reaperExcludes = [
    "(link2ea://launchgame|/Electronic Arts/EA Desktop)"
    "^[^ ]*/reaper SteamLaunch AppId=[0-9]+ Install=1( |$)"
    "iscriptevaluator\\.exe"
    "/Steam/legacycompat/"
    # .NET Framework offline/web installers (NDP), not game executables.
    "(^|/| )[Nn][Dd][Pp][0-9][0-9A-Za-z._-]*\\.([Ee][Xx][Ee])\"?( |$)"
  ];

  excludes = reaperExcludes ++ [
    "xalia/xalia\\.exe"
    "wineserver"
    "/winetricks"
    "[A-Za-z]:/[Ww][Ii][Nn][Dd][Oo][Ww][Ss]/"

    "/steamapps/compatdata/"
    "bin/d3ddriverquery64\\.exe"
    "pv-adverb"
    "pressure-vessel/bin/pressure-vessel-wrap"
    "pressure-vessel/libexec/steam-runtime-tools-0/srt-bwrap"

    "ProjectZomboid64 -servername"
    "/Windower\\.exe"

    "Black Tree Gaming Ltd/Vortex"
    "Vortex/Vortex\\.exe"
    "ModOrganizer\\.exe"
    "MO2/mods"
    "MO2/explorer\\+\\+"
    "MO2/loot/lootcli\\.exe"

    "/[^/ ]*[Ll]aunch(er|[Pp]ad)[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Ss][Ee][Tt][Uu][Pp][^/ ]*\\.exe( |$)"
    "/[^/ ]*[Ii]nstall[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Uu]pdat[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Rr]edist[^/ ]*\\.exe( |$)"
    "/oalinst\\.exe( |$)"
    "/_?_?[Cc]ommon[Rr]edist/"
    "/[Rr]edist/"
    "/[Ii]nstall(ers?)?/"
    "/dotnet"
    "/7z\\.exe"

    "(^|/)(yay|pacman|pgrep|find|xargs|grep|awk|rsync|tar|cat)[[:space:]]"
    "^([^ ]*/)?(sudo|doas|run0|timeout|time)( -[ugCDhpr] [^ ]+| -[^ ]+| [0-9.]+[smhd]?)* ([^ ]*/)?(yay|pacman|pgrep|find|xargs|grep|awk|rsync|tar|cat)[[:space:]]"
    "^[^ ]*\\.sh( |$)"
    "^([^ ]*/)?(ba|da)?sh( -[^ ]+)* [^ ]*\\.sh( |$)"
  ];
  nonGameAppIds = [
    431960
    365670
    1905180
    280680
    431730
    404790
    629520
    993090
  ];

  envMarkers = [
    "LUTRIS_GAME_UUID"
    "HEROIC_APP_NAME"
  ];
  envGameMarkers = [
    "APPIMAGE"
  ];
in
{
  inherit slashTolerant nonGameAppIds envMarkers envGameMarkers;
  game = join games;
  exclude = join excludes;
  reaperExclude = join reaperExcludes;
}
