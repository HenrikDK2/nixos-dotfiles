# What gameboostd treats as a game. Built-in data, not a setting: detection
# needs no configuration. Each list is one POSIX ERE per entry, matched
# against the process command line (arguments joined by spaces, at most 4 KiB).
#
# Every "/" also matches "\" (Wine rewrites argv to the Windows command
# line): outside a bracket expression "/" becomes "[/\]", inside one the "\"
# is added to the class. Edits are checked at build time against
# tests/cmdlines.tsv (see default.nix).
{ lib }:

let
  # slashTolerant ERE: the rewrite described above. Tracks backslash escapes
  # outside brackets, "[^", a leading "]" and "[:class:]"-style items, so a
  # "/" inside "[^/ ]" stays inside its bracket expression.
  slashTolerant = re:
    let
      step = st: c:
        if st.esc then st // { out = st.out + c; esc = false; prev = c; }
        else if st.cls != null then
          # inside [:…:], [.….] or [=…=]: ends at the matching "x]"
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
          else if c == "]" then st // { out = st.out + c; br = false; prev = c; }
          else if c == "/" then st // { out = st.out + "/\\"; first = false; prev = c; }
          else st // { out = st.out + c; first = false; prev = c; }
        else if c == "\\" then st // { out = st.out + c; esc = true; prev = c; }
        else if c == "[" then st // { out = st.out + c; br = true; first = true; caret = false; prev = c; }
        else if c == "/" then st // { out = st.out + "[/\\]"; prev = c; }
        else st // { out = st.out + c; prev = c; };
      init = { out = ""; esc = false; br = false; first = false; caret = false; cls = null; prev = ""; };
    in
    (lib.foldl' step init (lib.stringToCharacters re)).out;

  join = list: lib.concatStringsSep "|" (map slashTolerant list);

  games = [
    # Every Steam launch (native or Proton) runs under Steam's reaper from the
    # first exec. " --" right after the id skips install scripts
    # ("AppId=N Install=1 --").
    "^[^ ]*/reaper SteamLaunch AppId=[0-9]+ --( |$)"

    ".*/proton waitforexitandrun"
    "minecraft.+\\.jar"
    "/Games/.+\\.(AppImage|x86_64|i386)( |$)"
    "/steamapps/common/.+\\.(AppImage|x86_64|i386)"
    "Hytale/.*/(HytaleClient|HytaleServer\\.jar)"
    "[A-Za-z]:/.+\\.exe"
    "ProjectZomboid64"
  ];

  # Exclusions that also apply to Steam's reaper: a whole Steam session that
  # is not a game. Everything else in `excludes` describes single programs
  # and is not applied to reapers, so a game whose Steam launch target is a
  # launcher keeps game mode for the whole session.
  reaperExcludes = [
    "(link2ea://launchgame|/Electronic Arts/EA Desktop)"
  ];

  excludes = reaperExcludes ++ [
    # Wine and Windows compatibility processes
    "xalia/xalia\\.exe"
    "wineserver"
    "/winetricks"
    "[A-Za-z]:/[Ww][Ii][Nn][Dd][Oo][Ww][Ss]/"

    # Steam runtime, compatibility tools, and internal processes
    "/Steam/legacycompat/"
    "/steamapps/compatdata/"
    "iscriptevaluator\\.exe"
    "bin/d3ddriverquery64\\.exe"
    "pv-adverb"
    "pressure-vessel/bin/pressure-vessel-wrap"
    "pressure-vessel/libexec/steam-runtime-tools-0/srt-bwrap"

    # Game servers and game-specific tools
    "ProjectZomboid64 -servername"
    "/Windower\\.exe"

    # Mod managers and related tools
    "Black Tree Gaming Ltd/Vortex"
    "Vortex/Vortex\\.exe"
    "ModOrganizer\\.exe"
    "MO2/mods"
    "MO2/explorer\\+\\+"
    "MO2/loot/lootcli\\.exe"

    # Launchers, installers, updaters and redistributables, by the .exe's own
    # name: "/[^/ ]*" keeps the match inside the last path component, so a
    # directory such as "Installed Games" or a launcher named earlier on the
    # command line does not veto the game. An .exe name containing a space
    # ("Game Launcher.exe") is not caught: the command line has lost its
    # argument boundaries.
    "/[^/ ]*[Ll]aunch(er|[Pp]ad)[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Ss]etup[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Ii]nstall[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Uu]pdat[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Rr]edist[^/ ]*\\.exe( |$)"
    "/dotnet"
    "/7z\\.exe" # archive extraction used by game launchers

    # Package managers, shell utilities, and scripts. Anchored to the program
    # name, so a game whose arguments contain e.g. "find " still matches, and
    # a Steam game whose launch target is a .sh script is not excluded.
    "(^|/)(yay|pacman|pgrep|find|xargs|grep|awk|rsync|tar|cat)[[:space:]]"
    # The same tools behind a wrapper that forks them (sudo find …, timeout
    # 60 rsync …): the wrapper process itself would be tracked otherwise.
    "^([^ ]*/)?(sudo|doas|run0|timeout|time)( -[ugCDhpr] [^ ]+| -[^ ]+| [0-9.]+[smhd]?)* ([^ ]*/)?(yay|pacman|pgrep|find|xargs|grep|awk|rsync|tar|cat)[[:space:]]"
    "^[^ ]*\\.sh( |$)"
    "^([^ ]*/)?(ba|da)?sh( -[^ ]+)* [^ ]*\\.sh( |$)"
  ];
in
{
  inherit slashTolerant;
  game = join games;
  exclude = join excludes;
  reaperExclude = join reaperExcludes;
}
