# What gameboostd treats as a game. Built-in data, not a setting: detection
# needs no configuration. Each list is one POSIX ERE per entry, matched
# against the process command line (arguments joined by spaces, at most 4 KiB).
#
# Every "/" also matches "\" (Wine rewrites argv to the Windows command
# line): outside a bracket expression "/" becomes "[/\]", inside one a "\"
# is added just before its closing "]" (where it can't be part of a range).
# Edits are checked at build time against tests/cmdlines.tsv (default.nix).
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
    # Every Steam launch (native or Proton) runs under Steam's reaper from the
    # first exec. " --" right after the id skips install scripts
    # ("AppId=N Install=1 --").
    "^[^ ]*/reaper SteamLaunch AppId=[0-9]+ --( |$)"

    ".*/proton waitforexitandrun"
    "minecraft.+\\.jar"
    # The program itself, not an argument: "cp …/Games/x.x86_64 /mnt" or
    # "gdb …/Games/x.x86_64" is not the game. A space before "/Games" (an
    # unusual install path) is not covered.
    "^[^ ]*/Games/.+\\.(AppImage|x86_64|i386)( |$)"
    "/steamapps/common/.+\\.(AppImage|x86_64|i386)"
    "Hytale/.*/(HytaleClient|HytaleServer\\.jar)"
    # Wine rewrites argv to the Windows command line. Require a drive path
    # at the start and an executable suffix, so Unix path lists and calls
    # such as os.execlp in shell arguments do not look like Wine games.
    "^\"?[A-Za-z]:/.+\\.exe\"?( |$)"
    "ProjectZomboid64"
  ];

  # Exclusions that also apply to Steam's reaper: a whole Steam session that
  # is not a game. Everything else in `excludes` describes single programs
  # and is not applied to reapers, so a game whose Steam launch target is a
  # launcher keeps game mode for the whole session.
  reaperExcludes = [
    "(link2ea://launchgame|/Electronic Arts/EA Desktop)"
    # Install scripts and redistributables Steam runs before a game's first
    # start, in a reaper session of their own.
    "^[^ ]*/reaper SteamLaunch AppId=[0-9]+ Install=1( |$)"
    "iscriptevaluator\\.exe"
    "/Steam/legacycompat/"
  ];

  excludes = reaperExcludes ++ [
    # Wine and Windows compatibility processes
    "xalia/xalia\\.exe"
    "wineserver"
    "/winetricks"
    "[A-Za-z]:/[Ww][Ii][Nn][Dd][Oo][Ww][Ss]/"

    # Steam runtime, compatibility tools, and internal processes
    "/steamapps/compatdata/"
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
    "/[^/ ]*[Ss][Ee][Tt][Uu][Pp][^/ ]*\\.exe( |$)"
    "/[^/ ]*[Ii]nstall[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Uu]pdat[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Rr]edist[^/ ]*\\.exe( |$)"
    "/oalinst\\.exe( |$)"
    # Whole folders of them ("_CommonRedist/DirectX/DXSETUP.exe",
    # "Installers/…"); "Installed Games" is not one.
    "/_?_?[Cc]ommon[Rr]edist/"
    "/[Rr]edist/"
    "/[Ii]nstall(ers?)?/"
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
  # Steam apps that are not games: they launch through Steam's reaper like
  # any game and stay resident, so they would hold game mode (and its CUPS
  # stop, maintenance freeze and upgrade deferral) for as long as they run.
  # The id is matched on the reaper's AppId= and, for its children (Proton's
  # .exe), on SteamGameId in their environment. SteamVR is a game host and
  # not listed.
  nonGameAppIds = [
    431960 # Wallpaper Engine
    365670 # Blender
    1905180 # OBS Studio
    280680 # Krita
    431730 # Aseprite
    404790 # Godot Engine
    629520 # Soundpad
    993090 # Lossless Scaling (runs alongside games, which are detected on their own)
  ];

  # Environment variables that mark a game launch the command line doesn't
  # show. Checked only for programs outside the system (not in the store,
  # the system profile or /usr) whose command line is no game.
  envMarkers = [
    "LUTRIS_GAME_UUID" # Lutris, every game it starts
    "HEROIC_APP_NAME" # Heroic, every game it starts
  ];
  # Variables whose value must itself be a game by the patterns above.
  envGameMarkers = [
    "APPIMAGE" # the .AppImage file: its unpacked binary has a command line of its own
  ];
in
{
  inherit slashTolerant nonGameAppIds envMarkers envGameMarkers;
  game = join games;
  exclude = join excludes;
  reaperExclude = join reaperExcludes;
}
