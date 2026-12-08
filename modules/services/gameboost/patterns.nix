# What gameboostd treats as a game: POSIX EREs matched against the space-joined
# command line (max 4 KiB). Each "/" also matches "\" (Wine). Tested against tests/cmdlines.tsv.
{ lib }:

let
  # "/" -> "[/\]"; inside brackets "\" is added before the closing "]" (can't form a range).
  slashTolerant = re:
    let
      step = st: c:
        if st.esc then st // { out = st.out + c; esc = false; prev = c; }
        else if st.cls != null then
          # inside [:…:], [.….] or [=…=]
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
    # Every Steam launch; " --" right after the id skips "Install=1" scripts.
    "^[^ ]*/reaper SteamLaunch AppId=[0-9]+ --( |$)"

    ".*/proton waitforexitandrun"
    "minecraft.+\\.jar"
    # Anchored so "cp …/Games/x.x86_64 /mnt" isn't the game; spaces before "/Games" miss.
    "^[^ ]*/Games/.+\\.(AppImage|x86_64|i386)( |$)"
    "/steamapps/common/.+\\.(AppImage|x86_64|i386)"
    "Hytale/.*/(HytaleClient|HytaleServer\\.jar)"
    # Wine: a leading drive path and .exe, so Unix path lists in arguments don't match.
    "^\"?[A-Za-z]:/.+\\.exe\"?( |$)"
    "ProjectZomboid64"
  ];

  # Also applied to the reaper (whole Steam sessions that aren't games). Other excludes
  # skip reapers, so a game launched via a launcher keeps game mode.
  reaperExcludes = [
    "(link2ea://launchgame|/Electronic Arts/EA Desktop)"
    # Pre-first-launch installers, each in its own reaper session.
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

    # Launchers, installers, updaters, redistributables, matched in the last path component
    # only (so "Installed Games" doesn't veto). Names with spaces aren't caught.
    "/[^/ ]*[Ll]aunch(er|[Pp]ad)[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Ss][Ee][Tt][Uu][Pp][^/ ]*\\.exe( |$)"
    "/[^/ ]*[Ii]nstall[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Uu]pdat[^/ ]*\\.exe( |$)"
    "/[^/ ]*[Rr]edist[^/ ]*\\.exe( |$)"
    "/oalinst\\.exe( |$)"
    # Whole folders of them ("_CommonRedist/DirectX/DXSETUP.exe", "Installers/…").
    "/_?_?[Cc]ommon[Rr]edist/"
    "/[Rr]edist/"
    "/[Ii]nstall(ers?)?/"
    "/dotnet"
    "/7z\\.exe" # archive extraction used by game launchers

    # Package managers, shell tools and scripts, anchored to the program name.
    "(^|/)(yay|pacman|pgrep|find|xargs|grep|awk|rsync|tar|cat)[[:space:]]"
    # The same tools behind a forking wrapper (sudo find …, timeout 60 rsync …).
    "^([^ ]*/)?(sudo|doas|run0|timeout|time)( -[ugCDhpr] [^ ]+| -[^ ]+| [0-9.]+[smhd]?)* ([^ ]*/)?(yay|pacman|pgrep|find|xargs|grep|awk|rsync|tar|cat)[[:space:]]"
    "^[^ ]*\\.sh( |$)"
    "^([^ ]*/)?(ba|da)?sh( -[^ ]+)* [^ ]*\\.sh( |$)"
  ];
  # Resident Steam apps that would otherwise hold game mode; matched on AppId= and
  # SteamGameId. SteamVR is a game host and not listed.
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

  # Mark a game launch; checked only for non-system programs whose command line isn't a game.
  envMarkers = [
    "LUTRIS_GAME_UUID" # Lutris, every game it starts
    "HEROIC_APP_NAME" # Heroic, every game it starts
  ];
  # Variables whose value must itself match the game patterns.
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
