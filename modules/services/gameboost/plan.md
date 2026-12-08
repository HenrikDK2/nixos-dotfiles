# GameBoost: plan for in-game adaptivity, a safe hook lifecycle, and declarative detection

> **Revision (owner direction):** everything is fully automatic. There are no opt-in options, no per-game profiles and no manual control surface. Detection data (patterns, markers, the non-game AppId list) is built-in module data, not user settings. Every feature either detects the hardware or situation it needs and turns itself on, or it is rejected. As a result, Phase 4 (per-game profiles), P3.5 (control socket, `gameboostctl`, `gameboost-run`), the `GAMEBOOST=0` per-launch opt-out and game-only sched_ext were dropped. They are listed in §7.

## 1. Executive summary

**What GameBoost does today**

- `gameboostd` is about 1,200 lines of C (`modules/services/gameboost/src/gameboostd.c`), uses about 220 KB of PSS, and runs at SCHED_IDLE / nice 19. It subscribes to proc-connector `PROC_EVENT_EXEC`. It checks each new process 1 s after its exec against one game ERE and one exclusion ERE. On a hit it runs a full `/proc` scan and enters game mode (`enter_game_mode`, gameboostd.c:741-766).
- On entry it writes `/run/gameboost/running.flag`, spawns `start.sh PID…` and `notify.sh`, sends `IGNORE` to the connector and blocks on a single pidfd for `pid[0]` (gameboostd.c:704-711, 1120-1123).
- `start.sh` applies about 17 tweaks: nice/ionice/cpu.weight, SATA/NVMe/PCIe power management, CPU (PPD hold or sysfs), GPU, PM QoS, CUPS, the background.slice freeze, deprioritisation, reclaim, desktop trims, the render-thread slice and the steamwebhelper pageout. It records originals in `/run/gameboost/state` and then stays resident for about 90 s for its follow-ups at +10, +30, +60 and +90 s (start.sh:389-401).
- When the tracked pid exits, the daemon rescans. It either switches tracking silently, without re-running start.sh (gameboostd.c:1014-1020), or calls `leave_game_mode`: unlink the flag, spawn `exit.sh` without waiting, and resume detection straight away (gameboostd.c:768-779).
- During play the daemon reacts to nothing except the tracked pid's exit and SIGTERM/SIGINT.

**Thesis.** Grow gameboostd into a small multiplexed supervisor, not a bigger script runner:

1. One `poll()` loop over a signalfd (now including SIGCHLD and SIGUSR1/2), the proc connector (kept on during play), the game pidfd and a PSI trigger (armed automatically when `/proc/pressure` exists).
2. Explicit states: IDLE, PENDING, STORM, GAME, GRACE and EXITING. Hooks are serialized and supervised: process groups, deadlines, logged exit status, and no `start.sh` running alongside `exit.sh`.
3. Every reaction during play goes through one single-flight hook, `adapt.sh`, which reuses start.sh's functions and its restore contract.
4. Detection patterns become Nix options, checked at build time against a regression corpus.
5. The restore records survive a crash, are replayed instead of re-derived, and are restored only when the value is still the one GameBoost wrote.

Every new event source costs **zero wakeups while idle**. The project's principles hold: tiny footprint, event-driven, no resident bash (start.sh even stops being resident for 90 s), idle priority for the daemon, and safe restore.

Lifecycle correctness comes first (Phases 0-1). Every adaptive feature in Phases 2-5 multiplies hook invocations, and today's exit/start race (hooks-map B1) would turn each of them into a corruption risk.

---

## 2. Current architecture and its limits

| Component | Today | Limit |
|---|---|---|
| Deployment | `gameboost.service`. `bash main.sh` builds the EREs and `exec`s gameboostd (main.sh:85-104). Nice 19, SCHED_IDLE, CPUWeight=1, IOWeight=1 (default.nix:176-185). `RuntimeDirectory=gameboost` without Preserve. ExecStopPost runs exit.sh if the flag exists (default.nix:166-167). | Hooks share CPUWeight=1 with the daemon. The ExecStopPost exit.sh inherits SCHED_IDLE and runs without LC_ALL=C. The RuntimeDirectory, including STATE, is wiped on every stop. |
| Signals | SIGTERM/SIGINT go to a signalfd whose return value is unchecked and which is never read (gameboostd.c:1099-1104, 1150). | No SIGCHLD, so hook statuses are never seen and zombies stay for the whole game. Any other signal kills the daemon. There is no external entry point. |
| Poll set | `{sigfd, sock | pidfd}` (gameboostd.c:1117-1142). | Blind during play: IGNORE is sent and `npending=0`, `nwatch=0` (map §9). |
| Detection | Exec, then `check_pending` at +1 s (929-978), Wine rename watch (806-871), full scan (482-549). | Patterns are hard-coded bash arrays (main.sh:19-81) checked only at runtime with `-n`. Exclusion bugs: glob-as-ERE, `Install.*\.exe` over the whole cmdline, case-sensitive `C:/windows/`. AppImages are effectively dead in the event path. |
| Tracking | One pidfd on `pid[0]`. A switch rewrites the flag only. | start.sh follow-ups keep using dead roots. Processes spawned after +60 s or reparented out of the tree are never boosted. |
| Leave | Kill only start.sh's bash pid. `unlink(flag)`. Spawn exit.sh without waiting. Resume detection. | B1: a new start.sh can run alongside exit.sh, which then deletes the new STATE, FROZEN and CUPS_STOPPED. Background jobs are orphaned. The gates open mid-restore. |
| Restore | `state` (`path=value`, first record wins), `cups`, `frozen`, `desktop`. exit.sh re-probes `is_laptop`, `GAMEBOOST_DESKTOP` and `GAMEBOOST_PMQOS`, and falls back to hard-coded defaults when there is no STATE (exit.sh:59-110). | Values that changed during the game are clobbered (B7). A crash mid-restore loses the records (B3). The fallbacks clobber user configuration (B6). |
| GPU | `profile_indices` takes the first field of the first matching line (start.sh:137-145). | Wrong on smu13.0.7's one-line layout: it writes index 0 (BOOTUP_DEFAULT) instead of 3D_FULL_SCREEN (B2, corrected in P0.6). |
| Tests | Only `tests/matrix.nix:83` (GAMEBOOST_DESKTOP for cosmic). Raw scripts are not shellchecked (default.nix:40-44). | Every bug in the maps was found by reading the code. |

---

## 3. Correctness fixes to do first

These are the accepted ideas that are bug fixes. They land in Phases 0-1 because later work depends on them.

| Bug (map ref) | Fix | Item |
|---|---|---|
| `signalfd()` unchecked; SIGTERM blocked forever if it fails (daemon #12) | Exit 1 on failure so Restart=on-failure retries | P0.1 / P1.1 |
| Exclusion patterns veto the Steam reaper and `/Installed Games/…`; glob-as-ERE; `C:/windows/` case; `$`-anchored `/Games/` (daemon #10) | Basename-scoped exclusions, case fix, `( |$)`, escaped dots, regression corpus | P0.2, P0.4 |
| AMD profile parsing on smu13.0.7's one-line layout writes BOOTUP_DEFAULT; B17 (no `*` row) | Format-independent tokenizer plus read-back verification | P0.6 |
| exit.sh racing a new start.sh; orphaned background jobs; flag unlinked before the restore (B1, B21, daemon #2/#14) | Process groups, EXITING state, exit.sh removes the flag itself just before `resume_deferred_upgrade` | P1.2, P1.3 |
| Exit/start thrash and notification spam on short gaps | GRACE state | P1.4 |
| Tracking switch never re-boosts (daemon #1, B9) | Rebase on switch | P1.5 |
| Restore records lost on crash; `is_laptop`/desktop re-derived at exit; no-STATE fallbacks; `=` split (B3, B5, B6, B12, B19, B24) | RuntimeDirectoryPreserve, record-driven exit.sh, idempotent ordering, startup recovery | P1.6 |
| ExecStopPost exit.sh at SCHED_IDLE and CPUWeight=1 without LC_ALL (B4) | `gameboostd -R` reset wrapper, unit-level `LC_ALL=C`, drop the unit weights | P1.6 |
| Unbounded shutdown `wait()`, notify.sh without timeouts, invisible hook failures (daemon #13) | SIGCHLD reaping, per-hook deadlines, logged statuses | P1.1 |
| Restoring stale originals over changes made during the game (B7); no-op restores (B18) | Compare-and-restore | P1.8 |
| `killall -9` heuristics (B16) | Per-prefix scoped cleanup | P1.7 |
| `appid=0` when `pid[0]` is not the reaper (daemon #19) | AppId from any found pid, with environ as fallback | P3.1 |
| Wine watch lost on storm or full scan; `queued` flag stuck after an overflow (daemon #3, #16) | Cheap watch fixes | P3.4 |
| `is_laptop` checks only BAT0/BAT1 (B5) | Scan `power_supply/*/type` (in start.sh, exit.sh and `lib/default.nix:43-48`) | P2.6 (fix applied regardless) |

---

## 4. Target architecture

### 4.1 State machine

```
            exec hit / startup scan                     tracked pid exits,
  +--------+  (scan finds game)     +--------+          rescan finds nothing     +--------+
  |  IDLE  |----------------------->|  GAME  |---------------------------------->| GRACE  |
  | listen |<--+                    | listen |<--------------------------------- | listen |
  +--------+   |                    | pidfd  |   hit during grace: re-track,     +--------+
     |  ^      |                    | (psi)  |   rebase, no exit.sh/notify          |
     |  |      | exit.sh reaped     +--------+                                      | grace_until
     v  |      | (want_enter?       ^   |  tracked pid exits, rescan finds game:    | passes or
  +---------+  |  -> scan)          |   |  switch + rebase (stays GAME)             | SIGTERM
  | PENDING |  |                    +---+                                           v
  | / STORM |  |                                                              +-----------+
  +---------+  +--------------------------------------------------------------|  EXITING  |
                                                                               | exit.sh   |
                                                                               | running;  |
                                                                               | hits only |
                                                                               | set       |
                                                                               | want_enter|
                                                                               +-----------+
```

PENDING and STORM keep today's semantics (map §2 C/D). STORM can now also happen inside GAME (P2.2).

### 4.2 Poll set and timers

| Slot | Fd | Present |
|---|---|---|
| p[0] | signalfd: TERM, INT, CHLD, USR1 (resume), USR2 (AC), HUP (log only) | always |
| p[1] | proc connector socket (EXEC, plus COMM while Wine is watched) | IDLE, GRACE, EXITING, GAME (P2.2); not polled in PENDING/STORM, as today |
| p[2] | game pidfd | GAME |
| p[3] | `/proc/pressure/memory` trigger fd, POLLPRI | GAME, if enabled (P2.3) |

Timeout = min(`next_due()`, `grace_until`, earliest hook deadline (only while a hook is alive), next follow-up deadline (GAME), adapt debounce). No wall-clock timers and no timer fds are needed. Everything folds into the existing `now_ms()`/`next_due()` style.

### 4.3 Hook model

```
           +--------------------- gameboostd (SCHED_IDLE) ----------------------+
           | hooks[]: {pid, kind, started, deadline}   each in its own pgid     |
           |   START  -> start.sh PIDS     (synchronous tweaks, then exits)     |
           |   EXIT   -> exit.sh           (never overlaps START or ADAPT)      |
           |   ADAPT  -> adapt.sh VERB... -- ROOTPIDS   (single-flight,         |
           |             pending bitmask: tree render pageout boost-cg demote   |
           |             reclaim resume ac)                                     |
           |   NOTIFY -> notify.sh MSG [NAME]                                   |
           +--------------------------------------------------------------------+
```

- `adapt.sh` sources `start.sh` as a library (BASH_SOURCE main guard) and calls `load_saved`, so every tweak applied during play goes through `set_saved` and the same restore records.
- Follow-ups (+10/+30/+60/+90) become daemon deadlines that dispatch adapt verbs. start.sh returns after its synchronous part (≤ about 6 s, bounded by the 5 s `gameboost-hold` start timeout), so no bash stays resident for 90 s.

### 4.4 Records and flag ownership

| File (`/run/gameboost/`, preserved across daemon restarts) | Writer | Reader / remover |
|---|---|---|
| `running.flag` | daemon (atomic tmp+rename) | **exit.sh removes it** just before `resume_deferred_upgrade`. The daemon unlinks it as a backstop after reaping exit.sh, and at startup. |
| `state` (v1: `path<TAB>original<TAB>applied`) | start.sh / adapt.sh `set_saved` | exit.sh: compare-and-restore, removed after the restore |
| `cups`, `frozen` | start.sh | exit.sh: each removed only after its restore |
| `desktop` (header `uid gid kind`) | trim_desktop | restore_desktop |
| `render` (`tid starttime oldslack`) | render picker | picker (repick or restart guard), exit.sh deletes it |
| `session` (baseline counters) | start.sh | exit.sh summary (P5.2) |
| `profile` | start.sh (P4) | status.sh |

### 4.5 Footprint budget

- **Idle:** fds are procfd, sigfd, the connector, and optionally the control listener. Wakeups: 0 (unchanged).
- **During play:** wakeups come from exec batches (about 0.02-0.1/s on a quiet desktop), child exits (about 4-6 per game), 4 follow-up deadlines, 2 render repicks, and the PSI trigger only while memory is stalling (rate-limited to 1 action per 30 s).
- **Code:** a few hundred more lines of C, a few KB of text. Target PSS ≤ 400 KB, enforced in P5.5.

---

## 5. Workstreams by phase

Each item lists **Goal / Design / Cost / Risks / Verify / Rating**, plus which accepted ideas it merges.

### Phase 0: safety nets and detection hygiene

These items have no behavioural change at runtime except the pattern fixes. They make everything after them testable.

#### P0.1 Static checks in the package build
*Merges: robust-build-static-checks, adapt-event-core §5.*

- **Goal:** catch shell and C regressions at `nixos-rebuild`, before they reach the restore path.
- **Design:**
  - `default.nix`: set `doCheck = true` and `nativeCheckInputs = [ pkgs.shellcheck ]`.
  - `checkPhase`:
    - `shellcheck -x -P scripts scripts/{start,exit,notify,session}.sh` (plus `adapt.sh` and `gpu.sh` once they exist; `main.sh` until P0.3 deletes it). Shellcheck failures are fatal; fix the current findings in the same change.
    - `$CC -fsyntax-only -Wall -Wextra -Wformat=2 src/*.c`. Warnings are visible but not `-Werror`.
    - Release flags stay `-O2 -s -Wall` (default.nix:28-30).
  - C fixes:
    - `if (sigfd < 0) { logmsg(...); return 1; }` after `signalfd()` (gameboostd.c:1104).
    - Log once if `setsockopt(SO_RCVBUFFORCE)` fails (gameboostd.c:~581).
    - Add a comment on `spawn()` that the vfork child makes only raw syscalls (sigprocmask, sched_setscheduler, setpriority, ioprio_set, setpgid, execv), which is the same shape as glibc `posix_spawn`. Keep vfork.
  - `-fanalyzer` and clang-tidy stay manual, outside the build.
- **Cost:** build time only.
- **Risks:** the first pass may surface many shellcheck findings. Fix them or add targeted `# shellcheck disable=` directives with a reason.
- **Verify:** introduce an unquoted `$var` in a test branch; the build must fail.
- **Rating:** impact low, effort S, risk low.

#### P0.2 `gameboostd -t`: pattern classifier, differential oracle and corpus
*Merges: profiles-pattern-testcases, robust-matcher-differential-fuzz (`-T`), the `-t` part of detect-strong-patterns.*

- **Goal:** semantic regression tests for detection, plus proof that the literal/seq fast path never disagrees with plain `regexec`.
- **Design:**
  - New CLI mode in `main()` (gameboostd.c:1047-1083). It runs before `/proc` is opened, like `-n`, so it works in the build sandbox. It reads lines from stdin, either `expect<TAB>cmdline` or bare `cmdline`. It truncates each cmdline to `CMD_MAX-1` to mimic `read_cmdline_fd` (gameboostd.c:415).
  - Per line it computes:
    - the fast path: `set_matches(&games)` and `set_matches(&excls)` separately, using split_alts, the literal and seq gates and lazy regcomp, exactly as in production;
    - the oracle: `regexec` of the whole game ERE and the whole exclusion ERE, compiled once (as `-n` does at 1071-1083).
  - It prints a three-way verdict, `game` / `excluded` / `none`. Fast/oracle disagreement prints `DIFF` and exits 2. An expectation mismatch exits 1.
  - Corpus: `modules/services/gameboost/tests/cmdlines.tsv`, added to the package fileset (default.nix:9-14 is currently `./src` and `./scripts` only). Initial lines:
    - Steam reaper lines: native, Proton, and one whose target is `…/Fallout4Launcher.exe`;
    - `proton waitforexitandrun`;
    - umu;
    - a Proton exe with a `Z:/` path;
    - a Minecraft jar;
    - `/home/u/Games/x.AppImage --fullscreen`;
    - `GameLauncherHelper.exe`;
    - `/Installed Games/x/game.exe`;
    - a lowercase `c:/windows/system32/…exe` helper and `C:/Windows/System32/rundll32.exe`;
    - `yay -S foo`;
    - sudo/timeout wrappers;
    - EA `link2ea://`.
  - State in the README that `-t` covers static classification only. It does not model the +1 s first check, the Wine rename watch or exec timing.
- **Cost:** a few dozen lines of C, CLI only. Zero resident cost.
- **Risks:** a corpus that encodes today's bugs as expectations would fail the build. Land it together with P0.4, or mark known-bad lines `expect=current` and flip them as each fix lands.
- **Verify:** wired into the P0.3 check derivation. A deliberately broken exclusion must fail the build.
- **Rating:** impact medium, effort S, risk low.

#### P0.3 Detection patterns as Nix options; exec gameboostd directly
*Merges: detect-nix-options, profiles-nix-pattern-options.*

- **Goal:** a bad pattern fails the build instead of putting the service into a Restart loop at boot. Pattern edits no longer recompile the C. This closes modules/performance/resource-plan.md:41/:674.
- **Design:**
  - New file `modules/services/gameboost/patterns.nix`: plain lists `games` and `excludes`, copied from main.sh:19-32 and :34-81. This is built-in module data, **not** a `dotfiles.*` option and not a `settings.nix` key, so detection needs no configuration.
  - Slash tolerance in Nix: a bracket-aware `foldl'` over `lib.stringToCharacters`.
    - Outside brackets, `/` becomes `[/\]`.
    - **Inside brackets, `/` becomes `/\`** (adding the other separator to the class).
    - It tracks `\` escapes outside brackets, `[^`, a leading `]`, and `[:…:]`.
    - The fixed exclusions in P0.4 need slashes inside brackets, so the naive `replaceStrings` is no longer enough. The P0.2 corpus covers this rewrite.
  - Join with `concatStringsSep "|"`.
  - Check derivation, added to `system.checks`:
    ```nix
    pkgs.runCommand "gameboost-patterns-check" { } ''
      export LC_ALL=C
      ${gb}/…/gameboostd -n -m ${lib.escapeShellArg game} -x ${lib.escapeShellArg excl}
      ${gb}/…/gameboostd -t -m ${lib.escapeShellArg game} -x ${lib.escapeShellArg excl} \
        < ${gb.src}/tests/cmdlines.tsv
      touch $out
    ''
    ```
  - `ExecStart = utils.escapeSystemdExecArgs [ gameboostd "-m" game "-x" excl "-d" scriptDir "-f" "/run/gameboost/running.flag" ]`, which handles `$`→`$$`, `%`→`%%` and backslashes.
  - `environment.LC_ALL = "C"`. This also gives the ExecStopPost exit.sh `LC_ALL`, which it lacks today.
  - Delete main.sh and its install line (default.nix:40-44).
  - `tests/matrix.nix`: assert that ExecStart contains `reaper SteamLaunch`.
  - No `-S` daemon flag.
- **Cost:** saves one bash per boot (negligible). No runtime change otherwise.
- **Risks:** any pattern change rewrites ExecStart, so a switch restarts the daemon mid-game and runs exit.sh. That is the same as any package change today; document it. The check runs the target binary at build time, which is fine on this native x86_64 host.
- **Verify:** `systemctl show -p ExecStart gameboost`. `gameboostd -1` on the machine prints the same pids as before. A pattern with an unbalanced `(` fails `nixos-rebuild`.
- **Rating:** impact medium, effort S-M, risk low.

#### P0.4 Fix the exclusion patterns
*detect-strong-patterns, corrected: no strong tier.*

- **Goal:** stop the over-broad exclusions from vetoing the Steam reaper and real games, and stop helpers from matching as games.
- **Design** (source form, before the slash rewrite):
  - Replace the glob-style and whole-cmdline exclusions with basename-scoped ones:
    - `/[^/ ]*[Ll]aunch(er|[Pp]ad)[^/ ]*\.exe( |$)`
    - `/[^/ ]*[Ss]etup[^/ ]*\.exe( |$)`
    - `/[^/ ]*[Ii]nstall[^/ ]*\.exe( |$)`
    - `/[^/ ]*[Uu]pdat[^/ ]*\.exe( |$)`
    - `/[^/ ]*[Rr]edist[^/ ]*\.exe( |$)`
  - `C:/windows/` becomes `[A-Za-z]:/[Ww][Ii][Nn][Dd][Oo][Ww][Ss]/`.
  - `/Games/.+\.(AppImage|x86_64|i386)$` becomes `…( |$)`.
  - Escape the dots in `d3ddriverquery64\.exe` and `xalia\.exe`.
  - `wine_lit` stays case-sensitive: loader argv is always lowercase.
  - **Optional second step (P0.4b): reaper exclusion set.** The fixed exclusions still veto a reaper whose target is a launcher exe, which loses the session-long reaper anchor. Add `-X ERE` (Nix: `detect.reaperExcludes`, default = the `link2ea://launchgame|/Electronic Arts/EA Desktop` group). When `is_reaper(cmd)` holds (first token's basename is `reaper` and the next token is `SteamLaunch`), `is_game` evaluates `-X` instead of `-x`. EA vetoes stay; generic launcher vetoes do not apply to reapers.
- **Cost:** none.
- **Risks:**
  - Exe names that contain spaces (`Game Launcher.exe`) escape `[^/ ]*`, because the flattened cmdline has lost argument boundaries (daemon #23). Accept this and add a corpus line documenting it.
  - P0.4b changes which pid is tracked for launcher-target Steam games: the reaper instead of the Wine exe. That is intended, but list it as an open question.
- **Verify:** the P0.2 corpus flips from `current` to correct.
- **Rating:** impact medium, effort S, risk low.

#### P0.5 Conflict warnings and matrix coverage
*interop-conflict-guards.*

- **Design:**
  - In `gameboost/default.nix`, add `warnings` (not assertions) for `programs.gamemode.enable` (renice and governor writes), `services.ananicy.enable` (renice), `services.system76-scheduler.enable` under any desktop (renice and cgroup weights), and `services.auto-cpufreq.enable` (governor/EPP). Each option path is guarded with `lib.attrByPath` so a missing option cannot break evaluation. Skip tlp and tuned, which nixpkgs already asserts against PPD.
  - `tests/matrix.nix`:
    - plasma case: `GAMEBOOST_DESKTOP == "plasma"`;
    - desktopAmd: `GAMEBOOST_PMQOS` matches `latency.gamePmQos.enable`, and `gameboost-hold` is `partOf` `gameboost.service`;
    - every case: `!programs.gamemode.enable`.
- **Cost:** evaluation only.
- **Rating:** impact low, effort S, risk low.

#### P0.6 Format-independent AMD power-profile selection

> **Correction after checking the kernel source.** The kernel has no name-only header layout. Every generation prints `INDEX NAME` pairs:
> - one pair per row (`%2d %14s%s:` in smu11, smu13.0.0, smu14 and vega20; `%3d %14s%s:` in vega10 and smu10; smu7 puts the `*` as a separate word);
> - **smu13.0.7** prints all pairs on one line (`%d %-14s%s`, after 30 spaces).
>
> Today's parser takes the first field of that line, so on 13.0.7 GPUs it writes index 0 (BOOTUP_DEFAULT) instead of 3D_FULL_SCREEN. The implemented parser (`scripts/gpu.sh` `pp_profile`) reads every `INDEX NAME[*]` pair on every line. It distrusts the whole file if an index is not its name's enum value, and reports the active profile only when exactly one is marked. The fixtures in `tests/` copy the kernel formats.
*Merges: hw-amdgpu-profile-parse, the parser part of profiles-gpu-profile.*

- **Goal:** select `3D_FULL_SCREEN` correctly on every kernel format (one pair per row, or smu13.0.7's single line), and never leave the GPU at `manual` without a profile.
- **Design:** new `scripts/gpu.sh`, sourced by start.sh and installed next to `session.sh`. status.sh sources it by store path, interpolated into the writeShellApplication text (one line of Nix). It uses bash builtins only (`read -ra`).
  1. **Pairs:** every `INDEX NAME[*][:]` pair on every line (one per row, or all on one line). The index must equal the name's `PP_SMC_POWER_PROFILE` enum value (BOOTUP_DEFAULT 0, 3D_FULL_SCREEN 1, POWER_SAVING 2, VIDEO 3, VR 4, COMPUTE 5, CUSTOM 6, WINDOW_3D 7, CAPPED 8, UNCAPPED 9). If any pair disagrees, the file is not trusted and no profile is written.
  2. **Active profile:** a `*` attached to the name or as the next word.
  3. `cur` = the single marked pair. If there are zero or several, **skip the profile write entirely** (fixes B17). power/control is still applied.
  4. Sequence in `set_gpu_performance` (start.sh:148-177):
     - save `prof=cur`, write `idx` with level `auto`, then re-parse and check that `cur == idx`;
     - only if that fails: `set_saved level=manual`, append `prof=cur` again, write, and re-parse;
     - if it still fails: immediately write back the saved level and log `<4>gameboost: GPU profile not applied (idx=… cur=… layout=…)`.
  5. checkPhase fixture test: `tests/pp_power_profile_mode.{smu11,smu13_0_0,smu13_0_7,smu7}` plus a no-`*` and a bad-index case (`tests/gpu-parse.sh`).
- **Cost:** none at runtime. It is fewer forks than today.
- **Risks:** an unknown layout. The skip path makes this safe.
- **Verify:** fixture test in checkPhase; on the machine, `gameboost-status` during a game shows the 3D_FULL_SCREEN index as current and the level `auto` (swsmu).
- **Rating:** impact medium (high on smu13.0.7 GPUs), effort S, risk low.

#### P0.7 NixOS VM test harness
*robust-nixos-vm-test.*

- **Goal:** one regression harness for the daemon and hooks. Assertions are added per phase.
- **Design:**
  - `tests/gameboost-vm.nix` with `pkgs.testers.runNixOSTest`, exposed as `checks.x86_64-linux.gameboost`. The flake has no `checks` output today.
  - A standalone node imports `gameboost/default.nix`, `latency.nix` and `maintenance.nix` plus a stub `dotfiles` option (`desktop = "none"`). It must not use the host config, because `nixosConfigurations` imports `/etc/nixos/hardware-configuration.nix` impurely.
  - User `alice` with linger, so a user manager runs; cpu is delegated to user@ by default. Fake game: a copy of coreutils `sleep` at `/opt/Games/fakegame.x86_64`, launched with `su alice -c 'systemd-run --user --scope /opt/Games/fakegame.x86_64 600'`. CUPS is enabled, and a long-running unit sits in `background.slice` so the slice can be frozen.
  - Phase 0 assertions, all with `wait_until_succeeds`:
    - the flag appears, nice is -11, the scope's cpu.weight is 1000, `cups.socket` is inactive, `background.slice` FreezerState is frozen;
    - after the kill, all of these are reverted;
    - after `kill -9` of gameboostd, ExecStopPost restores, the unit restarts and the game is re-detected;
    - a burst of about 5,000 execs logs `storm`, and a game started during it is detected within 25 s.
  - Added later: relaunch race (P1.3), grace (P1.4), crash mid-exit (P1.6), late child (P2.2), budget (P5.5).
  - Out of scope: cpufreq, amdgpu, NVMe and PPD branches, which QEMU does not have.
- **Cost:** CI/build time only.
- **Rating:** impact high, effort L, risk low.

---

### Phase 1: lifecycle core

#### P1.1 Signal plane, reaping and hook supervision
*Merges: adapt-event-core §1, robust-hook-supervision, robust-structured-journal-log (daemon part).*

- **Goal:** see every hook's outcome, bound every hook's runtime, give the daemon external entry points, and keep shutdown inside the stop timeout.
- **Design:**
  - Mask SIGTERM, SIGINT, SIGCHLD, SIGUSR1, SIGUSR2 and SIGHUP. Create `signalfd(-1, &ss, SFD_CLOEXEC|SFD_NONBLOCK)` and check the result. **Keep SIGCHLD at SIG_DFL**: SIG_IGN would auto-reap and break `waitpid`. The vfork child already clears the mask (gameboostd.c:667-683), so hooks start with no blocked signals.
  - Drain `struct signalfd_siginfo` until EAGAIN and coalesce:
    - CHLD: loop `waitpid(-1, &st, WNOHANG)` until 0 or ECHILD;
    - USR1: set `EV_RESUME`;
    - USR2: set `EV_AC`;
    - HUP: log "reload not supported; restart the unit" and ignore;
    - TERM/INT: start shutdown.
  - Hook table: `struct hook { pid_t pid; uint8_t kind; int64_t started, deadline; uint8_t stage; } hooks[6]`.
    - On reap, log `<4>gameboost: start.sh exited 1 after 2.3 s` for non-zero or signalled statuses. Status 127 is logged as "exec failed". Status 0 is not logged.
    - Deadlines: start.sh 30 s once P2.1 makes it short (120 s until then), exit.sh 8 s, notify.sh 5 s, adapt.sh 30 s.
    - On expiry: `kill(-pgid, SIGTERM)`, deadline += 2 s, then `SIGKILL`.
  - Shutdown:
    - GAME or GRACE: leave (spawn exit.sh).
    - Always: `SIGKILL` the notify pgids at once, then keep polling the sigfd and reaping until exit.sh is reaped or its deadline passes; then `unsubscribe()` and return 0.
    - In `default.nix`, set `TimeoutStopSec = "15s"` so the 8 s exit.sh deadline plus the kill escalation fits inside it. DefaultTimeoutStopSec is 10 s (boot.nix:60).
  - `notify.sh`: `busctl --timeout=2` at notify.sh:24; wrap `notify-send` in `timeout -k 1 3`. coreutils is already on the PATH.
  - `logmsg` gets a syslog priority prefix: `<6>` by default, `<4>` for hook failures, deadline kills and storms. journald parses it on stdout (SyslogLevelPrefix=yes is the default). Enter, switch and exit lines get `session=<since> appid=N`, so `journalctl -u gameboost -g session=…` isolates one game. No native-protocol socket, MESSAGE_IDs or catalog.
- **Cost:** one wakeup per child exit (about 4-6 per game) and per external signal. Zero while idle.
- **Risks:** misclassifying a wakeup as terminate, which is today's behaviour (gameboostd.c:1150). The handler must dispatch on `ssi_signo`.
- **Verify:**
  - `systemctl kill -s USR1 gameboost` no longer kills the daemon.
  - A stub `busctl` that sleeps 60 s does not stop `systemctl stop gameboost` from finishing in under 15 s.
  - The journal shows hook statuses.
- **Rating:** impact high, effort M, risk medium.

#### P1.2 Hooks in their own process groups
*Merges: detect-handoff-rebase (daemon part), robust-hook-serialization §1, adapt-event-core §2.*

- **Design:**
  - Call `setpgid(0,0)` in the spawn child before `execv`, for every hook, so the P1.1 deadlines can kill whole groups. glibc's `posix_spawn` with POSIX_SPAWN_SETPGROUP does exactly this in a CLONE_VFORK child.
  - Store `pgid = pid`.
  - `leave_game_mode` and every switch: `kill(-start_pgid, SIGTERM); waitpid(start_pid, …)`.
  - Non-interactive bash has no job control, so the `&` subshells (freeze, reclaim, trim_desktop, pageout) stay in the group and are reached. The kernel releases `DESKTOP.lock` (flock on fd 8) when they die.
  - Fix B12 in start.sh in the same change: record `kded freespacenotifier` **before** `unloadModule` (start.sh:530-531), as the effects already are. Restoring a module that was never unloaded is a harmless `loadModule`.
- **Cost:** none.
- **Risks:** a trim killed mid-run leaves effects unloaded but recorded. They are restored, which is consistent.
- **Verify:** VM: end the game within 5 s of start; no `start.sh` descendants remain (`pgrep -g`).
- **Rating:** impact medium, effort S, risk low.

#### P1.3 EXITING state and flag ownership
*Merges: detect-exit-grace (EXITING), robust-hook-serialization §2, §3, §5, adapt-event-core §3.*

- **Goal:** start.sh never runs alongside exit.sh. The upgrade and maintenance gates stay closed until the restore that matters is done, yet the deferred upgrade still resumes.
- **Design:**
  - `leave_game_mode()`: kill the start pgid, `exit_pid = spawn(exit.sh)`, `state = EXITING`, `game_mode = 0`, keep EXEC listening and pending checks. A hit in `check_pending` while EXITING only sets `want_enter = 1` and does not call `scan_and_maybe_enter()`.
  - **The daemon no longer unlinks the flag before exit.sh.** exit.sh's `main` becomes:
    1. load_state
    2. SATA, NVMe and PCIe restores
    3. CPU
    4. GPU
    5. kill_lingering_processes
    6. `rm -f "$STATE"`
    7. thaw_maintenance
    8. start_cups
    9. **`rm -f "$FLAG"`**
    10. resume_deferred_upgrade
    11. restore_desktop
  - Rewrite the comment at exit.sh:223-228. The order keeps auto-update's Gate 1 (auto-update/main.sh:38-49) passing when `resume_deferred_upgrade` starts `nixos-upgrade.service`. The `systemctl is-active gameboost.service` check stays, so stops and crashes still do not resume the upgrade. The maintenance gate (maintenance.nix:26-29) keeps testing existence only and now stays closed through the sysfs restore, thaw and CUPS start.
  - SIGCHLD reaps `exit_pid`: log the status, `unlink(flag)` as a backstop, `state = IDLE`, and if `want_enter`, run `scan_and_maybe_enter()`. A deadline kill (8 s) is handled like a reap.
- **Cost:** none. One extra SIGCHLD wakeup that already exists in P1.1.
- **Risks:**
  - If the daemon crashes during EXITING while the flag still exists, ExecStopPost runs exit.sh a second time. That is safe only after P1.6: no fallbacks, and each record is removed after its restore, so P1.6 is a **co-requisite**.
  - A hung `restore_desktop` flock is bounded by the 8 s deadline.
- **Verify:** VM: kill the fake game and relaunch it within 0.5 s. The journal shows start.sh spawned after exit.sh was reaped, STATE exists, `cups.socket` is inactive, and the slice is frozen. A deferred-upgrade marker is consumed exactly once.
- **Rating:** impact high, effort M, risk medium.

#### P1.4 GRACE: absorb short gaps
*Merges: detect-exit-grace (GRACE), robust-hook-serialization §4.*

- **Design:**
  - In `on_game_exit`, when the rescan finds nothing:
    - set `state = GRACE`, `grace_until = now + GRACE_MS`;
    - keep the flag and all settings;
    - make sure EXEC listening is on (`listen_for(EXEC)`; it is already on after P2.2);
    - the poll timeout becomes `min(next_due, grace_until)`.
  - A hit during GRACE runs a full scan. If something is found: `write_flag`, `track`, then rebase (P1.5) with no exit.sh and no notify. Log `<6>Game resumed within grace: PID=…`.
  - When `grace_until` passes: `leave_game_mode()` (P1.3) and one "power-saving" notification. SIGTERM during GRACE leaves immediately.
  - `GRACE_MS` is a C constant, initially **5000**. The proposals ranged from 2-3 s to 10 s; this is an open question. A Nix option is optional and comes later.
  - No `grace=1` flag key, so status.sh's nounset parsing is not touched.
- **Cost:** none while idle. At most one extra timeout per game end.
- **Risks:**
  - GRACE extends game mode by 5 s after every game, which is harmless.
  - Steam games keep the reaper alive for the whole session, so GRACE mainly helps non-Steam Wine launcher handoffs and self-restarting games.
- **Verify:** VM: kill the game, start it again after 2 s. No exit.sh, a single notification, and the flag stays present the whole time.
- **Rating:** impact high, effort S (on top of P1.3), risk low.

#### P1.5 Rebase the per-process boost on every switch
*detect-handoff-rebase.*

- **Design:**
  - The switch branch of `on_game_exit` (1014-1020) and a re-detection during GRACE kill the old start pgid if it is still alive and spawn `start.sh --rebase PID…` with every found pid.
  - start.sh: `case $1 in --rebase) shift; load_saved; boost_tree "$@"; follow_up "$@"; exit;; esac`. After P2.1 this becomes "daemon re-arms the follow-up deadlines with the new roots + `adapt.sh tree`".
  - Render marker: the picker writes `/run/gameboost/render` as `tid starttime oldslack`, with starttime from field 22 of `/proc/TID/stat`. Any later pick (rebase, repick, a new start.sh after a daemon restart) skips when that TID still exists with the same starttime. This fixes the second-thread case after a restart (start.sh:322-323) **only together with P1.6's RuntimeDirectoryPreserve**, because otherwise the marker is wiped on restart.
- **Cost:** one short bash per switch. Switches are uncommon.
- **Value note:** nice, ioprio and cgroup are inherited across fork, so descendants of the old roots keep their boost. What is gained: the render pick, the +90 s pageout, and boosts for games that are not descendants.
- **Rating:** impact medium, effort S, risk low.

#### P1.6 Crash-safe, record-driven restore
*Merges: robust-durable-journal, profiles-hook-knobs (exit.sh environment independence), robust-stoppost-priority, sched-hooks-subcgroup (minimal version).*

- **Design:**
  1. `RuntimeDirectoryPreserve = "yes"` on `gameboost.service`. `/run` is still cleared at reboot.
  2. **exit.sh reads no environment and makes no decisions.**
     - Stop `gameboost-pmqos` unconditionally (`--no-block`; harmless when the unit is absent; exit.sh:53-54).
     - Restore SATA, NVMe and ASPM from STATE regardless of `is_laptop`. STATE holds only what start.sh wrote.
     - trim_desktop writes the header `uid gid kind`, and `restore_desktop` dispatches on `kind` instead of `GAMEBOOST_DESKTOP` (exit.sh:198).
     - This makes the proposed `decisions` file unnecessary.
  3. **Delete the hard-coded no-STATE fallbacks** (exit.sh:59-110, 139-169): no record means nothing was changed. This fixes B6 and removes the unredirected writes of B24.
  4. **Idempotency:** each record file is removed only after its restore. Reorder `start_cups` and `thaw_maintenance`, which currently remove the file before acting. Each step must be safe to re-run.
  5. `=` parsing: `f=${line%=*} v=${line##*=}` (values never contain `=`). This is superseded by the TAB format in P1.8.
  6. **Startup recovery** replaces the bare `unlink(flag)` (gameboostd.c:1097): unlink the flag, `stat()` state/cups/frozen/desktop, run the startup scan. If no game is found and any record is non-empty, spawn exit.sh in EXITING. If a game is found, start.sh re-seeds from the existing STATE, as today (start.sh:21-27).
  7. **Crash-path priority:** `gameboostd -R PROG ARGS…` applies spawn's reset (SCHED_OTHER, nice 0, ioprio BE/4; shared code with `spawn()`) and `execv`s. Set `ExecStopPost = "-${gameboostd} -R ${scriptDir}/exit.sh"`, and move the flag test into exit.sh: `[ -e "$FLAG" ] || [ -s "$STATE" ] || [ -e "$CUPS_STOPPED" ] || [ -e "$FROZEN" ] || [ -e "$DESKTOP" ] || exit 0`.
  8. Unit weights: drop `CPUWeight = 1` and `IOWeight = 1`. Keep Nice=19, CPUSchedulingPolicy=idle and IOSchedulingClass=idle for the daemon, and update the comment at default.nix:176-185. IOWeight has no effect on NVMe with the `none` scheduler, and the daemon's runtime is negligible, so the group weight costs nothing measurable. start.sh's boost and the blocking hold start are no longer throttled to about 1% of system.slice during a `nix build` (modules/performance/resource-plan.md:678). `Delegate=`/`CLONE_INTO_CGROUP` is not needed.
- **Cost:** none.
- **Risks:** preserved records can be read by a **newer** exit.sh after a switch to a new store path. Keep parsing the old `path=value` lines (P1.8 detects the format).
- **Verify:** VM:
  - `kill -9` the daemon while exit.sh is inside a stubbed slow `busctl`. After the automatic restart, CUPS is active, the slice is thawed and the sysfs fixtures are restored.
  - Run exit.sh twice by hand. The second run is a no-op.
- **Rating:** impact medium-high, effort M, risk medium.

#### P1.7 Scoped lingering-process cleanup
*crit-scoped-cleanup.*

- **Design:** replace `kill_lingering_processes` (exit.sh:116-132) with a background job that runs after the restores:
  - wait up to 3 s for the normal teardown;
  - for each `winedevice.exe`, read `WINEPREFIX` from its own `/proc/PID/environ` (`mapfile -d ''`);
  - kill a prefix's infrastructure (wineserver, services.exe, winedevice.exe, plugplay.exe, explorer.exe, rpcss.exe, svchost.exe, tabtip.exe, conhost.exe) **only if no other process with that prefix is alive**: SIGTERM, then SIGKILL 2 s later, by pid;
  - kill `gamescopereaper` only when its parent is no longer a gamescope process, and only for uid ≥ 1000;
  - drop the global `pgrep -fc '\.exe$'`.
- **Rating:** impact low, effort S, risk low.

#### P1.8 Compare-and-restore, record format v1, logged write failures
*Merges: crit-cas-restore, robust-structured-journal-log (hook part).*

- **Goal:** never clobber a value that LACT, PPD, powerdevil, systemd or the user changed during the game (B7). Make repeated application during play (resume, AC, rebase) restore-safe. Make failed writes visible.
- **Design:**
  - STATE becomes `v1` on its first line, then `path<TAB>original<TAB>applied`. This also fixes B19.
  - `set_saved`:
    - record the original first (as today);
    - write;
    - read back with builtins, applying the same `[x]` strip;
    - for `pp_power_profile_mode`, read back through `gpu.sh` (the index of the `*` profile);
    - if the read-back differs from the requested value: store `applied='-'` and print `<4>gameboost: write FILE=VALUE failed` with a builtin `printf`.
  - exit.sh walks records newest-first and handles each path once, at its last record:
    - `original` = the path's **first** recorded original;
    - `applied` = its last recorded applied value;
    - if `current == original`: silent no-op;
    - if `current == applied`: write the original;
    - if `applied == '-'`: skip (removes B18's no-op restores);
    - otherwise: log `<4>PATH changed during game (applied -> current), leaving it`.
  - The newest-first, per-path-once order keeps the GPU invariant: the profile record at L175 is the newest for `pp_power_profile_mode`, so the profile is restored while the level is still `manual`, then the level. Concurrent appends from start.sh and adapt.sh stay safe under the first-original rule.
  - Old-format lines (no TAB) are parsed with `IFS='='` (last `=`) and restored unconditionally.
  - start.sh and exit.sh each print one summary line: `gameboost: applied N, failed M` / `restored N, left K, failed M`.
- **Cost:** a few builtin reads. No forks.
- **Risks:** files that cannot be read back cleanly. Normalisation lives in one function.
- **Verify:** stub sysfs in the VM: change a value mid-game; exit.sh leaves it and logs it.
- **Rating:** impact medium, effort S, risk low.

---

### Phase 2: in-game adaptivity

#### P2.1 `adapt.sh` and daemon-driven follow-ups
*adapt-event-core §4.*

- **Goal:** one serialized way to say "do X now during the game", and no bash resident for 90 s.
- **Design:**
  - Add a main guard at the end of start.sh: `[[ ${BASH_SOURCE[0]} == "$0" ]] && main "$@"`.
  - New `scripts/adapt.sh`:
    ```bash
    . "${0%/*}/start.sh"; load_saved
    verbs=(); while [[ $1 != -- && $# -gt 0 ]]; do verbs+=("$1"); shift; done; shift
    for v in "${verbs[@]}"; do
      [ -e "$FLAG" ] || exit 0
      case $v in
        tree) boost_tree "$@" ;; render) boost_render_thread "$@" ;;
        pageout) pageout_steam_helper ;; boost-cg) boost_cgroups "$@" ;;
        demote) deprioritize_background ;; reclaim) reclaim_idle_apps "$@" ;;
        resume) adapt_resume ;; ac) adapt_ac ;;
      esac
    done
    ```
    The root pids come after `--`.
  - Daemon:
    - state: `adapt_pid`, a `pending` bitmask, and an argument buffer (the current found set, up to 256 pids, plus up to 16 `boost-cg` pids);
    - adapt.sh is spawned only in GAME, with no exit.sh in flight and start.sh already reaped; otherwise the bits stay pending; everything pending is dropped on leave;
    - single-flight: when SIGCHLD reaps the adapt pid and bits are pending, spawn again with every pending verb.
  - **Follow-ups become deadlines:** `fu[] = {+10 tree, +30 render, +60 tree, +90 pageout}`, armed at entry and re-armed from the switch time on a rebase. Remove `follow_up` from start.sh's `main` (start.sh:638). start.sh then returns after its synchronous part, its deadline drops to 30 s, and P1.5's `--rebase` turns into "re-arm + `adapt.sh tree`".
- **Cost:** 4 deadline wakeups per game, replacing 4 `sleep`s in a 90 s bash. Fewer resident processes.
- **Risks:** the start.sh refactor touches the hook path; guard it with P0.1 shellcheck and the P0.7 VM test.
- **Rating:** impact high (enabler), effort M, risk medium.

#### P2.2 Exec events during play; boost late game processes in C
*adapt-follow-tree, corrected.*

- **Goal:** boost processes started after +60 s, reparented out of the tree, or forked by unboosted ancestors (pressure-vessel, bwrap, Proton's python), and demote deprioritised apps started during the game (B15), without bash `/proc` walks.
- **Design:**
  - `enter_game_mode` no longer calls `stop_listening()`. EXEC stays on, without COMM. The game-mode branch (gameboostd.c:1165-1170) is restructured: p[1]=sock, p[2]=pidfd; drain events, run the storm checks and `check_pending` as in the normal branch. Remove the dead `if (!game_mode)` guard (907) and the `game_mode` toggle in `on_game_exit` (1007-1009).
  - Game-mode check of a pending pid:
    1. **member** if `is_game(cmd)` (a direct hit, added to the root set R; rewrite the flag), or if a ppid walk of ≤64 hops (`/proc/PID/stat` after the last `") "`) reaches a tgid in R, stopping at pid ≤ 1. Cgroup membership never counts: that would boost steam and steamwebhelper. Steam's reaper is a child subreaper, so Proton descendants stay under it.
    2. Skip comm `wineserver` and `steamwebhelper`.
    3. Wine rule, the exact equivalent of `wine_sets_nice` (start.sh:246-262): argv0 is a Windows path or a `wine`/`wine64`/`*-preloader` binary, **and** `prlimit(pid, RLIMIT_NICE, NULL, &rl)` gives a soft limit above 20 or unlimited. Such processes get ionice only.
    4. For each `/proc/PID/task/TID`: `if (getpriority(PRIO_PROCESS, tid) > -11) setpriority(PRIO_PROCESS, tid, -11)`, and `syscall(SYS_ioprio_set, IOPRIO_WHO_PROCESS, tid, IOPRIO_PRIO_VALUE(IOPRIO_CLASS_BE, 0))`.
    5. If the member's `0::` cgroup is not in the daemon's boosted set (seeded from the roots' cgroups at entry), queue `boost-cg PID`, so `cpu.weight` goes through `set_saved`.
    6. If a non-member's cgroup matches the deprioritise globs (`…/app.slice/app-*[tT]hunderbird*`, `app-*[qQ][bB]ittorrent*`), queue `demote`.
  - Storm in game mode: IGNORE and log. At storm end, re-listen and queue one `tree` verb (one bash walk) to catch up.
  - Once this lands, remove the `+10/+60 tree` deadlines from P2.1.
  - The daemon stays SCHED_IDLE. A separate, default-off switch `dotfiles.gameboost.daemonNormalPriorityInGame` raises it to SCHED_OTHER nice 19 for the duration of game mode (`sched_setscheduler`/`setpriority` at enter and leave), measured A-B-B-A as modules/performance/latency.md requires.
- **Cost:** one wakeup per 1 s exec batch, only while execs happen: about 0.02-0.1 wakeups/s during play, about 10-30 µs of `/proc` reads per pid. Today's two bash `tree_pids` walks cost more than 100 ms of CPU each at about 500 processes.
- **Risks:**
  - Boosting the wrong process. Mitigated by ancestry-only membership, the skip list and the exact Wine rule.
  - At SCHED_IDLE under full saturation the boost can lag, which is the reason for the switch.
- **Verify:**
  - VM: the fake game double-forks a child at +70 s that reparents to `systemd --user`. With the child launched under the reaper-like root, nice is -11 within 2 s. A new Thunderbird-named scope gets `cpu.idle=1`.
  - P5.5 counts context switches.
- **Rating:** impact high, effort M-L, risk medium.

#### P2.3 Memory-pressure trigger during play
*adapt-psi-memory.*

- **Design:**
  - At entry: `open("/proc/pressure/memory", O_RDWR|O_NONBLOCK|O_CLOEXEC)`, `write(fd, "some 150000 2000000", …)`, poll for POLLPRI. Global PSI stays available: boot.nix:36's `cgroup_disable=pressure` disables only the per-cgroup files. Close the fd in `leave_game_mode`, which removes the trigger.
  - On POLLPRI, rate-limited to one action per 30 s, queue `reclaim`.
  - `adapt.sh reclaim` recomputes the game cgroups from the current root pids' `0::` lines (not a stale CG_DONE). It reclaims **25% on the first run and 10% afterwards** from each non-game `app.slice` child above 64 MiB, with `swappiness=200` (kernel ≥ 6.12; 7.3 is in use). `background.slice` is included only behind `dotfiles.gameboost.reclaimBackgroundSlice` (default off; it is frozen and capped at MemoryHigh=4G).
  - Add `[ -f "$FLAG" ] || return` per cgroup in both the start-time and the adapt reclaim (B14).
  - After three triggers in a row with less than 256 MiB eligible, close the trigger for the rest of the game.
  - Skip logging `avg10`, or read it through a separate fd at trigger time.
- **Cost:** zero while there is no memory stall. At most one wakeup per 2 s window while stalling, and one action per 30 s.
- **Risks:**
  - Thrashing an app the user alt-tabs to; the 10% re-trigger fraction and the backoff limit this.
  - The POLLPRI wakeup can be delayed under CPU saturation at SCHED_IDLE, which is acceptable.
- **Verify:** VM with a `stress-ng --vm` hog: the trigger fires, reclaim runs, and the backoff closes the fd.
- **Rating:** impact medium, effort S, risk low.

#### P2.4 Render-thread repick and restart guard
*Merges: adapt-render-repick, sched-native-slice-setter, the marker from detect-handoff-rebase.*

- **Goal:** pick the right render thread after long loading phases, never give the slice to two threads, and reset a thread that loses it.
- **Design:**
  - Keep the picker in bash as the `render` verb. Deadlines at +30 s (P2.1), **+150 s and +600 s**.
  - The marker `/run/gameboost/render` (`tid starttime oldslack`) is preserved across restarts (P1.6).
  - **Hysteresis:** switch only if the current pick is gone, below 20% busy, or the new candidate is at least 1.5 times busier.
  - On a switch, reset the old thread: `chrt -o -T 0 -p 0 TID` (runtime 0 resets the custom slice on 6.12+), with nice preserved (see below), and restore its old timerslack.
  - Remove the dead debugfs `base_slice_ns` probe (start.sh:338; boot.nix:22 sets `debugfs=off`). Keep the sched_ext skip.
  - **Before adding any C:** check `chrt --version` on the host (nixpkgs 27.05pre ships util-linux ≥ 2.41, so `-T` with SCHED_OTHER very likely works; the 2.39.3 failure was seen only in the container). Check that nice is preserved: `ps -L -o tid,ni,comm` after `chrt` should still show -11.
  - Only if nice is not preserved, add `gameboostd -S TID NS`: `sched_getattr`, refuse unless SCHED_NORMAL, keep the returned `sched_nice`, set `sched_runtime = NS` (0 clears), `sched_setattr`, then write `/proc/TID/timerslack_ns`. Use `SYS_sched_getattr`/`SYS_sched_setattr` from `<sys/syscall.h>`. Do not detect an existing slice from `sched_runtime`: the kernel reports the effective slice, which for untouched threads is the base slice (about 3 ms). The marker file is the source of truth.
- **Cost:** 3 picks per game, each a 3 s sample over about 100-300 small files.
- **Rating:** impact low-medium, effort S, risk low.

#### P2.5 Re-check after suspend/resume
*adapt-resume-reapply.*

- **Design:**
  - `gameboost-resume.service`: oneshot, `WantedBy` and `After` = suspend.target, hibernate.target, hybrid-sleep.target and suspend-then-hibernate.target; `ExecCondition=test -f /run/gameboost/running.flag`; `ExecStart=systemctl kill --kill-whom=main -s SIGUSR1 gameboost.service`. **It ships in the same change as P1.1**, because SIGUSR1 kills today's daemon.
  - `adapt.sh resume`:
    - read the current GPU profile, x3d mode, governor and EPP;
    - re-run `set_gpu_performance`, the x3d write and `set_cpu_performance` (idempotent: `set_saved` keeps the originals, and P1.8 records the applied values);
    - log any value that had drifted;
    - start `gameboost-hold` only if `ppd_drives_cpu` and the unit is no longer active (pairs with P2.7), and pmqos likewise;
    - on laptops, re-evaluate AC (shared with P2.6);
    - re-run the render pick only if the marker is missing or names a dead thread.
- **Cost:** one transient unit and one daemon wakeup per resume.
- **Verify on hardware:** whether amdgpu and amd_x3d_vcache keep their mode across S3 (open question).
- **Rating:** impact low, effort S, risk low.

#### P2.6 Laptops: follow AC changes during play
*adapt-ac-uevent, corrected: no netlink socket in the daemon.*

- **Design:**
  - **Always**, regardless of form factor: fix `is_laptop`/`on_ac` in start.sh, exit.sh and `lib/default.nix:43-48` to scan `/sys/class/power_supply/*/type` for `Battery` (with `scope != Device`), and for `Mains` or `USB` with `online=1`.
  - Laptop only (`formFactor == "laptop"`):
    - `services.udev.extraRules`: `SUBSYSTEM=="power_supply", ATTR{type}=="Mains", ACTION=="change", TAG+="systemd", ENV{SYSTEMD_WANTS}+="gameboost-ac.service"`;
    - oneshot `gameboost-ac.service` with the flag `ExecCondition` and `systemctl kill --kill-whom=main -s SIGUSR2 gameboost.service`;
    - the daemon debounces 2 s and queues `ac`.
  - `adapt.sh ac`:
    - **AC off:** stop hold and pmqos (`--no-block`) and restore only the cpu, x3d and gpu pattern groups, **without deleting STATE lines**. Factor `restore_saved` groups out of exit.sh into a shared function.
    - **AC on:** re-run `set_cpu_performance`, `set_gpu_performance` and `hold_wakeup_latency`. This also re-acquires the hold that powerdevil cancels on its own AC switch (kwin.nix:30-33).
- **Cost:** zero on desktops. One unit per AC change on laptops.
- **Verify:** stub test with fake `power_supply` entries, since it cannot be checked on the desktop.
- **Rating:** impact low (zero on this host; the BAT fix matters everywhere), effort M, risk low.

#### P2.7 `gameboost-hold` notices a cancelled hold
*Merges: adapt-hold-watch, interop-ppd-hold-events.*

- **Design** (`src/gameboost-hold.c`):
  - After READY, replace `sigwait()` with a poll loop over a signalfd (TERM, INT) and `sd_bus_get_fd`/`sd_bus_get_events`/`sd_bus_get_timeout`, calling `sd_bus_process`. `sd_event` with `sd_event_add_signal` is equivalent.
  - Matches:
    - `sd_bus_match_signal(bus, NULL, PPD_NAME, PPD_PATH, PPD_NAME, "ProfileReleased", cb, &cookie)`, where the callback compares the cookie;
    - `NameOwnerChanged` on `org.freedesktop.DBus` filtered to `PPD_NAME` with an empty new owner (a PPD restart does not drop the dbus-daemon connection);
    - `PropertiesChanged(PerformanceDegraded)`, which is logged and put into `sd_notify("STATUS=…")`.
  - On release or owner loss: log ActiveProfile if it is readable, `sd_notify("STATUS=released by profile change")`, and **exit 3 without ReleaseProfile and without re-acquiring** (re-acquiring could loop against powerdevil's AC switching).
  - Unit: `SuccessExitStatus=3`. There is no Restart= to prevent.
  - status.sh: if the flag exists and `ExecMainStatus=3`, show "released by profile change"; also show `StatusText`.
  - Optional: pass the game name from the flag as `argv[1]` (the reason shown by `powerprofilesctl`).
  - Keep the unit-name test in `ppd_drives_cpu`. The tuned-ppd provider detection is dropped.
- **Cost:** zero wakeups while held.
- **Rating:** impact low, effort S, risk low.

---

### Phase 3: detection quality and identity

#### P3.1 Game identity in the flag, the status and notifications
*Merges: detect-game-identity (identity part), profiles-daemon-resolve §1, profiles-flag-identity, interop-notify-identity-actions, corrected.*

- **Design:**
  - Daemon: in `full_scan`, record the first `AppId=<digits>` across **all** found cmdlines, parsed as `uint64` via `memmem` and `strtoull`. Fall back to `\0SteamGameId=` in `pid[0]`'s `/proc/PID/environ` (non-Steam shortcuts use 64-bit values).
  - `exe=` is the basename of the first Windows `.exe` token, else argv0. Sanitise it to printable characters, drop `=` and newlines, and cap it at 64 bytes.
  - New flag keys are additive. The gates test existence only. status.sh gets nounset defaults.
  - notify.sh gets an optional second argument, the display name, resolved in notify.sh with builtins: the `"name"` from `appmanifest_<appid>.acf` in the user's `steamapps` and `libraryfolders.vdf` paths, else `exe`, sanitised as in status.sh:34. Message: "Performance mode: <name>". No envp plumbing: the name goes in argv. If an env var is ever needed, build an envp **before** vfork and use `execve`; never `setenv` in the vfork child.
  - One notification on a tracking switch: "Now tracking <name>".
  - Script failures go to the journal (P1.1) and notify only on exec failure (127).
  - No action buttons.
- **Rating:** impact low, effort S, risk low.

#### P3.2 Built-in "not a game" AppId list
*Merges: detect-game-identity deny list, profiles-appid-ignore. Revised: no per-launch opt-out, no user list.*

- **Goal:** stop long-lived Steam apps that are not games (Wallpaper Engine, soundboards, tools) from holding game mode, the CUPS stop, the freeze and the upgrade deferral indefinitely (map bug 5), with no user action.
- **Design:**
  - `-I id,id…`: a sorted `uint64` array searched with `bsearch`. The ids come from a built-in list in `patterns.nix`: known non-game Steam apps such as Wallpaper Engine (431960). SteamVR is a VR-game host and is **not** on the list. Only ids that were verified to launch through `reaper SteamLaunch` and stay resident go on it.
  - **Filter in `full_scan` only.** It builds the found set for entry and for `on_game_exit`'s rescan, and `check_pending` hits only trigger a scan. For each candidate: AppId from its cmdline, else `SteamGameId` from its environ. `SteamGameId` is inherited by the whole Steam launch tree, so the Proton/Wine `.exe` child of an ignored app is dropped too.
  - A 16-entry ring of `(tgid, starttime)` for ignored pids avoids re-reading environ on repeated scans.
- **Cost:** environ reads only for game hits during scans.
- **Rating:** impact medium, effort S, risk low.

#### P3.3 Environment markers for non-Steam launchers and AppImages
*detect-env-markers.*

- **Design:** only for a pending check that did **not** match on cmdline:
  1. `readlinkat(procfd, "PID/exe")`. Continue only if the target is outside `/nix/store/`, `/run/current-system/`, `/run/wrappers/` and `/usr/`. This keeps store builds and bwrap/pressure-vessel processes off the path.
  2. One read of at most 16 KiB from `/proc/PID/environ`, then `memmem` for NUL-anchored markers from `-e` (a built-in list in `patterns.nix`). Defaults:
     - `APPIMAGE=`, whose **value** must match the game ERE (e.g. `/Games/…\.AppImage`). This fixes the dead AppImage event path: AppRun replaces the runtime by exec, and the forked FUSE child is never exec'd.
     - `LUTRIS_GAME_UUID=` and `HEROIC_APP_NAME=`, once a launch is checked to carry them.
     - Never `SteamGameId`/`SteamAppId` (fossilize_replay and Steam tools carry them). `GAMEID` is optional.
  3. A marker hit is still subject to the exclusions. `full_scan` applies the same test to non-matching processes that pass the exe gate, so the following scan includes the hit.
- **Cost:** one readlink per non-matching exec; environ reads only past the gate. Builds from `$HOME` pass the gate, but the storm logic bounds that.
- **Rating:** impact medium, effort M, risk medium.

#### P3.4 Wine rename watch robustness
*detect-wine-watch-robust, cheap fixes only.*

- **Design:**
  - (a) `stop_listening()` no longer clears `watch[]`. When listening resumes (end of storm, end of GRACE, `on_game_exit`), queue an immediate check for each watched tgid, drop expired entries, and re-enable COMM only if entries remain.
  - (b) `full_scan` seeds `watch_add` for non-matching, non-excluded cmdlines containing `wine`, but only for processes younger than `WATCH_MS`: starttime (field 22) against `CLOCK_BOOTTIME` and `_SC_CLK_TCK`.
  - (c) Clear `watch[i].queued` when `queue_check` overflows.
  - (d) When the list is full, evict the entry with the earliest deadline and log at most once a minute.
  - Keep the 120 s cap and add no activity extension: COMM events are system-wide.
- **Rating:** impact low, effort S, risk low.

### Phase 4: system policy during play

These are hook-side tweaks, independent of each other unless noted. They share one helper in `session.sh`:

```bash
unit_prop()   { systemctl set-property --runtime "$1" "${@:2}"; }                  # system manager
uunit_prop()  { systemctl --user -M "$1@" set-property --runtime "${@:2}"; }       # user manager
```

Restores always use an **empty-assignment reset** (`CPUWeight=`, `AllowedCPUs=`, `MemoryLow=`) and run **unconditionally** in exit.sh, so a lost record heals at the next exit. Runtime drop-ins also vanish at reboot or logout. Never use `systemctl revert`.

#### P4.1 Demote nix-daemon builds while a game runs
*sched-nix-daemon-idle.*

- start.sh, next to `deprioritize_background`: `unit_prop nix-daemon.service CPUWeight=idle` (systemd ≥ 252 maps this to `cpu.idle=1`). exit.sh: `unit_prop nix-daemon.service CPUWeight=`.
- No IOWeight change: NVMe uses `none`, and IOSchedulingClass=idle is already set (nix.nix:22-23).
- status.sh shows nix-daemon's CPUWeight.
- Fix the comment at nix.nix:19-21: hand-started builds compete at system.slice vs user.slice weight 100:100, and SCHED_BATCH does not help across slices.
- Lock-holding risk is the same as the existing freeze; cpu.idle still gets a small weight and does not starve indefinitely.
- **Rating:** impact medium, effort S, risk low.

#### P4.2 Unit properties instead of raw cgroupfs writes for app weights
*sched-unitprops-not-cgroupfs.*

- **First verify** whether `systemctl --user daemon-reload` mid-game resets a raw-written `cpu.idle`. If it does not, this item is low priority.
- If it does: for the Thunderbird/qBittorrent scopes, `uunit_prop <user> <unit> CPUWeight=idle`, with the unit name taken from the last path component. Record `user unit` in a records file and reset with `CPUWeight=` at exit. Keep the raw write as the fallback when the user manager is unreachable.
- **Rating:** impact low, effort S, risk low.

#### P4.3 The game tree in its own transient scope
*sched-game-scope.*

- **Keep** renice and ionice (the only measured result: start.sh:318-320).
- After `boost_tree`, in the background, call as the user (`session.sh` `as_user`):
  ```
  busctl --user --timeout=2 call org.freedesktop.systemd1 /org/freedesktop/systemd1 \
    org.freedesktop.systemd1.Manager StartTransientUnit 'ssa(sv)a(sa(sv))' \
    gameboost-game-<rootpid>.scope fail 3 PIDs au N <tree tgids> Slice s app.slice CPUWeight t 1000 0
  ```
  Never include steam or steamwebhelper tgids. Name the scope by pid, not appid, to avoid collisions with a lingering wineserver.
- At +10 s, use `AttachProcessesToUnit` for any root children still outside the scope.
- On success, skip the `set_saved` cpu.weight write on Steam's scope; the scope dies with the game, so nothing needs restoring. On failure (no bus, uid < 1000, unit exists), fall back to today's write.
- **Found by the P0.7 VM test:** the existing `cpu.weight=1000` write on the game's cgroup (start.sh `set_process_priority`) only works when the cpu controller is enabled in that cgroup. systemd's user manager enables it on demand, only when some unit under the slice asks for CPU settings. On a stock user manager the file does not exist, and start.sh logs "could not set cpu.weight". A transient scope created with `CPUWeight=1000` makes systemd enable the controller along the path, so this item also makes the weight boost reliable. Its priority is raised accordingly.
- **Verify:** `/proc/PID/cgroup`, Steam still shows Running, the Stop button still works, and pressure-vessel's cgroup view, for both a Proton and a native game.
- **Rating:** impact medium, effort M, risk medium.

#### P4.4 Background work off the V-Cache CCD
*sched-bg-cpuset-topology. Automatic: acts only on hardware where it applies.*

- No option. Act only if `/sys/bus/platform/drivers/amd_x3d_vcache/*` exists **and** there are at least 2 distinct `cache/index3/shared_cpu_list` values. Background set = the L3 domain with the smaller `index3/size` (the frequency CCD).
- `unit_prop nix-daemon.service AllowedCPUs=<set>` and the same for `background.slice`. Never `system.slice` or `user.slice`. exit.sh resets with `AllowedCPUs=`.
- This does nothing on single-CCD or non-X3D parts, so it is safe to ship enabled everywhere.
- **Rating:** impact low, effort M, risk low.

#### P4.6 `vm.watermark_scale_factor` during play
*hw-watermark-headroom.*

- No option: a fixed value (125) in start.sh. It ships only if the A-B-B-A measurement below shows fewer direct-reclaim stalls; otherwise the item is dropped. start.sh `set_saved /proc/sys/vm/watermark_scale_factor` next to `stop_cups`. exit.sh restores it in an unconditional group (P1.8 compare-and-restore).
- P1.6 makes an interrupted restore recoverable, which answers the verifier's concern about a value left set.
- Measure A-B-B-A with `pgscan_direct` against `pgscan_kswapd` and `allocstall_*`.
- **Rating:** impact low, effort S, risk low.

#### P4.7 MemoryLow on the game's cgroup chain
*hw-game-memory-low. Automatic; ships only if the measurement below shows a benefit.*

- At +60 s (an adapt verb), set `MemoryLow = min(memory.current × 1.1, 50% MemTotal)` on the game unit and `app.slice` (user manager), and on `user@UID.service`, `user-UID.slice` and `user.slice` (system manager). Set the ancestors to the sum.
- Document the correct `memory_recursiveprot` semantics: unclaimed parent protection is distributed to children in proportion to usage, so the extra 10% leaks to siblings. That is harmless, and memory.low is best effort.
- Records go to a records file; exit.sh resets with `MemoryLow=`.
- Measure with pgscan/pgsteal in the game's `memory.stat` under a memory hog.
- **Rating:** impact low, effort M, risk medium.

#### P4.8 OOM bias toward keeping the game
*crit-oom-protect-game.*

- In the per-pid boost loop: if `/proc/PID/oom_score_adj` is 0, write `-100`. Never overwrite non-zero values (CEF and Chromium children set their own). No restore. No option: always on.
- Document that the compositor is not protected, so values far below -100 risk killing the session first.
- **Rating:** impact low, effort S, risk medium.

#### P4.9 Session holds: notification DND and idle inhibit
*Merges: hw-idle-inhibit, interop-session-inhibits.*

- **Step 1 (config only):** Plasma's automatic Do-Not-Disturb for fullscreen apps through plasma-manager, after checking the key exists on Plasma 6.8.3.
- **Step 2 (automatic idle inhibit during game mode, so controller-only play never dims, locks or suspends):** `gameboost-inhibit@.service` with `User=%i`, `Type=notify`, `TimeoutStartSec=5s`, `PartOf=gameboost.service`, hardened like hold (no capabilities, `RestrictAddressFamilies=AF_UNIX`), and `DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/%i/bus`.
  - The helper (about 60 lines, modelled on `gameboost-hold.c`) calls `org.freedesktop.ScreenSaver.Inhibit("GameBoost","Game running")` and, on Plasma, `org.freedesktop.PowerManagement.Inhibition.Inhibit`, which also blocks idle suspend. Method timeout 2 s, then `READY=1` and `sigwait`. Release happens on disconnect.
  - start.sh: `systemctl start --no-block gameboost-inhibit@<uid>` in the background block next to `trim_desktop` (uid from `/proc/$1`, uid ≥ 1000, Plasma only). exit.sh: `stop --no-block`.
  - No option. Document that the screen does not lock during game mode; P3.2 and P1.4 keep false positives short.
- **Rating:** impact medium, effort S, risk low.

#### P4.10 Game mode as systemd targets
*interop-systemd-targets.*

- `gameboost-game.target` (`Conflicts=gameboost-idle.target`, `RefuseManualStart=yes`) and `gameboost-idle.target` (`WantedBy=multi-user.target`).
- start.sh: `systemctl start --no-block gameboost-game.target` next to `stop_cups`. exit.sh **and** ExecStopPost: always start `idle.target` with `--no-block` (it fails harmlessly during shutdown).
- A built-in list in the gameboost module (CUPS first) generates `partOf` and `wantedBy` drop-ins for idle.target. It is not a user option. Document that listed units also start at boot and restart after every game, and that socket-activated services must list the `.socket`.
- Migrate CUPS to it. Hold, pmqos and the freeze stay as they are: hold relies on a failing `systemctl start` to fall back, and the slice is frozen, not stopped.
- Requires P1.3, otherwise the exit's idle start can be queued after the next game's game start.
- **Rating:** impact low, effort S, risk low.

---

### Phase 5: observability and restore engine v2

#### P5.1 Hook-side structured logging
- Done in P1.8 (write failures and summary lines) and P1.1 (daemon priorities and session tag). Here: add `<4>` warnings when the hold start fails and when pmqos fails to start.
- **Rating:** impact medium, effort S, risk low.

#### P5.2 Per-game session record
*robust-session-record.*

- At entry, start.sh writes `/run/gameboost/session`: `/proc/uptime`, the game cgroup's `cpu.stat` `usage_usec` and `throttled_usec`, the `total=` of `/proc/pressure/{cpu,memory,io}`, and `/proc/vmstat` `pswpin`/`pswpout`.
- At exit, **before** the restores, exit.sh logs one line: duration, cpu_s, throttled_ms, PSI deltas, swap deltas, and k10temp/amdgpu `temp*_input`. Fields whose cgroup is gone are omitted.
- Optional: the daemon opens the game cgroup's `memory.peak` at entry, writes to it to reset the per-fd peak (6.12+), keeps the fd and passes the value at leave. Otherwise label it "scope peak (includes Steam)".
- No history file.
- **Rating:** impact low, effort S, risk low.

#### P5.3 `gameboost-status` completeness and `--verify`
*robust-status-json-verify.*

- `exec 3<"$flag" 2>/dev/null || { echo idle; exit 0; }` fixes the errexit race.
- Report the `FreezerState` of background.slice, the DESKTOP records, every CPU policy grouped by value, the profile, and the hold StatusText.
- exit.sh copies the restored entries to `state.last`. `--verify` lists "changed since restore" entries and exits 1.
- `--json` only once a consumer exists (the VM test).
- **Rating:** impact low, effort S, risk low.

#### P5.4 Typed undo journal
*crit-typed-undo-journal.*

- Only after P0.7 can run start.sh and exit.sh against a fake sysfs tree.
- One append-only `/run/gameboost/journal` (`v1`, then TAB-separated typed records: `sysfs` with compare-and-restore fields, `unit-stopped`, `unit-started`, `frozen`, `prop`, `kwin-effect`, `kded`, `nice PID STARTTIME OLD`), each written **before** its action. exit.sh walks it newest-first, dispatching on type, with idempotent undos.
- Progress goes to an append-only `journal.done`, so the journal is never rewritten.
- A comment in start.sh and exit.sh documents the cross-type order: hold stop before the cpufreq restore, desktop last.
- Migrate one type at a time (sysfs, then cups/frozen, then desktop, then the P5 props) and keep reading the legacy files until all writers have moved.
- Value grows with the number of P5 tweaks.
- **Rating:** impact medium, effort L, risk medium.

#### P5.5 Footprint budget in the VM test
*crit-footprint-budget-test.*

- **Idle:** stop the test VM's timers, then gameboostd's `voluntary_ctxt_switches` over 30 s must be ≤ 2 + 2 × the exec bursts the test triggers.
- **Exec noise:** 2,000 execs in 10 s give about 1 wakeup per batch or storm mode, and 0 wakeups within 3 s of the noise ending.
- **Game mode:** ≤ 2 switches per 30 s plus deadline wakeups. `Pss` (smaps_rollup) ≤ 400 KB. fd count equals the expected count.
- **No bash** in `gameboost.service`'s `cgroup.procs` while idle, or more than 5 s after start.sh's synchronous part.
- Helpers are checked only for no growth in RSS and fds. Print the measured values on failure.
- **Rating:** impact low, effort S, risk low.

---

## 6. Prioritized summary

| # | Item | Phase | Impact | Effort | Risk | Depends on |
|---|---|---|---|---|---|---|
| P1.3 | EXITING state; exit.sh owns flag removal | 1 | high | M | medium | P1.1, P1.2, P1.6 |
| P1.1 | Signal plane, SIGCHLD reaping, hook deadlines, bounded shutdown | 1 | high | M | medium | P0.1 |
| P1.4 | GRACE window | 1 | high | S | low | P1.3 |
| P2.1 | adapt.sh + daemon-driven follow-ups | 2 | high | M | medium | P1.1-P1.3 |
| P2.2 | Exec events during play; C follow-tree; late demote | 2 | high | M-L | medium | P2.1 |
| P0.7 | NixOS VM test harness | 0 | high | L | low | — |
| P1.6 | Crash-safe record-driven restore; `-R`; unit weights | 1 | med-high | M | medium | — |
| P0.2 | `gameboostd -t` classifier + corpus | 0 | medium | S | low | — |
| P0.3 | Patterns as Nix options, build-time check, no main.sh | 0 | medium | S-M | low | P0.2 |
| P0.4 | Exclusion pattern fixes (+ optional `-X`) | 0 | medium | S | low | P0.2 |
| P0.6 | AMD profile parser + read-back | 0 | medium | S | low | — |
| P1.2 | Process groups for hooks; kded record order | 1 | medium | S | low | — |
| P1.5 | Rebase on switch; render marker | 1 | medium | S | low | P1.2 (P1.6 for the marker) |
| P1.8 | Compare-and-restore, STATE v1, logged failures | 1 | medium | S | low | — |
| P2.3 | PSI memory trigger → targeted reclaim | 2 | medium | S | low | P2.1 |
| P3.2 | Built-in non-game AppId list | 3 | medium | S | low | P3.1 |
| P3.3 | Env markers (AppImage, Heroic/Lutris) | 3 | medium | M | medium | — |
| P4.1 | nix-daemon cpu.idle during play | 4 | medium | S | low | — |
| P4.3 | Game transient scope (also makes the cpu.weight boost reliable) | 4 | high | M | medium | — |
| P4.9 | DND config / idle inhibit helper | 4 | medium | S | low | — |
| P5.1 | Hook-side structured logging | 5 | medium | S | low | P1.8 |
| P5.4 | Typed undo journal | 5 | medium | L | medium | P1.6, P1.8, P0.7 |
| P0.1 | Shellcheck + `-Wextra` in build; signalfd check | 0 | low | S | low | — |
| P0.5 | Conflict warnings + matrix checks | 0 | low | S | low | — |
| P1.7 | Scoped lingering-process cleanup | 1 | low | S | low | — |
| P2.4 | Render repick + restart guard (C only if needed) | 2 | low-med | S | low | P2.1, P1.6 |
| P2.5 | Resume re-apply (SIGUSR1) | 2 | low | S | low | P1.1, P2.1 |
| P2.6 | Laptop AC follow (+ BAT detection fix) | 2 | low | M | low | P2.1 |
| P2.7 | gameboost-hold release detection | 2 | low | S | low | — |
| P3.1 | Game identity in flag/status/notify | 3 | low | S | low | — |
| P3.4 | Wine watch robustness | 3 | low | S | low | — |
| P4.2 | Unit properties for app weights | 4 | low | S | low | verify first |
| P4.4 | X3D background AllowedCPUs (auto-detected) | 4 | low | M | low | — |
| P4.6 | watermark_scale_factor during play | 4 | low | S | low | P1.8 |
| P4.7 | MemoryLow on game chain (measure first) | 4 | low | M | medium | — |
| P4.8 | oom_score_adj -100 | 4 | low | S | medium | — |
| P4.10 | game/idle systemd targets | 4 | low | S | low | P1.3 |
| P5.2 | Per-game session record | 5 | low | S | low | P5.1 |
| P5.3 | status completeness + `--verify` | 5 | low | S | low | P1.8 |
| P5.5 | Footprint budget test | 5 | low | S | low | P0.7 |

Suggested PR order:
1. P0.1, P0.2+P0.4, P0.3, P0.6, P0.5
2. P0.7 (skeleton)
3. P1.1+P1.2+P2.5 unit
4. P1.6+P1.3+P1.4
5. P1.8, P1.5, P1.7
6. P2.1, then P2.2, P2.3, P2.4, P2.7, P2.6
7. Phases 3-5, in priority order. P4.1 can land any time after P1.6.

---

## 7. Rejected ideas

**Dropped by owner direction (fully automatic, no per-game configuration):**

- **Opt-in per-game profiles** (old Phase 4: a `games.<n>` schema, skip lists, generated `select.sh`). These are manual per-game configuration.
- **Control socket, `gameboostctl` and `gameboost-run`** (old P3.5). A manual control surface. Missed games are fixed in the built-in patterns and markers; false positives in the built-in exclusions and the non-game AppId list.
- **`GAMEBOOST=0` per-launch opt-out** (from old P3.2). A manual per-game launch option.
- **Game-only sched_ext** (old P5.5). Needs the owner to choose a scheduler, and SCHED_IDLE and `cpu.idle` semantics depend on the BPF scheduler, so it is not safe to enable automatically.

**Rejected by verification:**

- **CPU-pressure trigger to demote background CPU hogs started during play.** The premise overstates the problem: app.slice siblings already lose to the game's cpu.weight of 1000 against a default of 100 (start.sh:290-299). The real cross-slice case, nix-daemon, is covered by P4.1.
- **Plasma KWin script to relax the game scope's weight while the game is unfocused.** Large effort (KWin JS, loadScript, user units, set-property bookkeeping) for an unmeasured benefit that exists only while the user is tabbed out.
- **Release the C-state hold on a thermal trip.** Inactive on the target: an AMD desktop with only k10temp has no passive CPU trip zone. gamePmQos is opt-in, and the idea adds about 120 generic lines.
- **One pidfd per tree root, and entering with the pid that hit.** Mostly existing behaviour already: `on_game_exit` rescans and switches, so game mode lasts while any match exists. The rest adds complexity for a race that rarely matters.
- **Detect a second game during play with batched exec listening.** It undercuts itself: it filters out descendants of tracked roots, yet the common "game after a resident launcher" case is a descendant. P2.2's follow-tree covers the boosting need.
- **Opt-in dormant-game check that drops boosts after idling.** Opt-in and off by default, against the "automatic, nothing per game" stance (modules/performance/latency.md:3), with fragile idle heuristics.
- **Template units for per-game PM QoS latency and power-profile hold.** PPD's HoldProfile accepts only `performance` and `power-saver`, so a hold template is meaningless. Per-game latency values have no measurement.
- **Per-game CPU placement (X3D CCD choice, AllowedCPUs on the game scope).** `systemctl --user set-property AllowedCPUs=` needs cpuset delegated to user@, and systemd's default delegation does not include it. Refuted as written.
- **Per-game memory policy knobs and opt-in THP collapse via process_madvise.** Per-game knobs are out of scope (fully automatic). Numeric fractions have no measurement behind them, and THP is already `always` with a tuned khugepaged.
- **Exclusive physical core for the render thread via PR_SCHED_CORE.** Very likely a net loss: any cookie enables the core-scheduling static key system-wide and forces SMT siblings idle.
- **Steer GPU and xHCI IRQs off the render thread's core during play.** The knobs exist, but the render thread migrates, the benefit is microseconds at most, and irqbalance and isolation were already rejected (modules/performance/latency.md:78).
- **Event-driven reclaim of background cgroups via a PSI trigger (the background-slice variant).** The design targeted the wrong cgroups and actions. The accepted, narrower P2.3 targets non-game app.slice children with backoff.
- **Detect suspend/resume with a cancel-on-set timerfd.** Real mechanism, but an indirect proxy (it fires on any clock set). The sleep-target unit plus SIGUSR1 (P2.5) is explicit and costs nothing.
- **Coordinate with lactd, or an optional LACT game profile.** LACT's config is GUI-managed and outside the repo, so there is no evidence of a conflict. GameBoost's override applies only during games; automatic LACT detection is an open question.
- **Opt-in network priority (nftables DSCP by cgroup, CAKE egress).** The mechanisms exist, but there is no evidence of bufferbloat and DSCP is ignored past the LAN. Shaping costs CPU and throughput.
- **Verify proc-connector subscriptions, add a pre-6.6 fallback and more fatal-signal handling.** Broken on the kernels it targets: on 6.6+ the ack (`PROC_EVENT_NONE`) is dropped by `cn_filter`, so it cannot be verified. The host runs 6.18 / 7.3.
- **Sandbox gameboost.service with exactly the capabilities the hooks need.** Poor cost/benefit on a single-user desktop where the threat (B20) is a local priority boost. Breakage would be silent behind `2>/dev/null`.
- **D-Bus-activated `com.feralinteractive.GameMode` shim.** Almost nothing in this setup calls libgamemode. It would misreport GameMode as present and collide with `programs.gamemode`.
- **Hand GPU tuning to LACT profiles when lactd manages the card.** The repo declares no LACT config, and `/etc/lact/config.yaml` is probably empty of GPU settings, so there is nothing to hand off to.
- **Adopt-or-restore at startup and live re-exec on config switch.** Weak trigger: upgrades and maintenance are gated on the flag, so restarts during a game happen only after a rare crash or a manual rebuild. P1.6's recovery covers the safety part.
- **Track game lifetime by the game scope's `cgroup.events` `populated`.** Real mechanism, but most of the benefit already exists: Steam's reaper lives the whole session, and the rescan on exit covers the rest. It would also couple exit detection to P4.3.

---

## 8. Decisions (formerly open questions)

The owner asked for these to be settled without them. Each is settled by a test in a container, the upstream source, or the "fully automatic" rule.

1. **Hardware (CPU, GPU, RAM):** no hardware is assumed. Everything is detected at runtime.
   - P0.6 parses every `pp_power_profile_mode` format in the kernel. This was checked against `swsmu/smu11`, `smu13_0_0`, `smu13_0_7`, `smu14_0_2` and `powerplay/hwmgr` (smu7, vega10/20, smu10). See the correction under P0.6.
   - P4.4 acts only on a dual-CCD X3D part.
   - P2.3, P4.6 and P4.7 size themselves from `MemTotal`.
2. **Grace window: 10 s.** Launcher-to-game handoffs (EA app, Ubisoft Connect, Heroic's Wine start) can take longer than 5 s. Desktop notifications go out only on a real enter or exit, after the grace window. A tracking switch does not notify, so the "Now tracking <name>" notification in P3.1 is dropped.
3. **Launcher-target Steam games: the reaper holds game mode for the whole session.** Implemented in P0.4b as `-X`. Reapers see only the EA exclusion (`patterns.nix` `reaperExcludes`).
4. **Daemon priority during play: always SCHED_IDLE, no switch.** If the connector buffer overflows because the daemon is starved, it falls back to a rescan, which is slower but correct.
5. **`chrt` custom slice keeps nice:** tested on kernel 6.18 with util-linux 2.42.4 (nixpkgs). `chrt -o -T 500000 -p 0 PID` sets `runtime 500000` and leaves nice at -11. util-linux 2.39 rejects `-T` for SCHED_OTHER; nixpkgs ships 2.42. P2.4 needs no C.
6. **Launcher markers:**
   - Lutris sets `LUTRIS_GAME_UUID` (lutris/game.py reads it back from the game thread's env).
   - Heroic sets `HEROIC_APP_NAME`, `HEROIC_APP_RUNNER` and `HEROIC_APP_SOURCE` (src/backend/launcher.ts).
   - P3.3 uses `LUTRIS_GAME_UUID=` and `HEROIC_APP_NAME=` as built-in markers.
7. **Plasma DND and idle:**
   - plasma-workspace's `donotdisturbsettings.kcfg` defaults `WhenFullscreen=true`, and this repo does not override it. P4.9 step 1 is therefore already in effect and is dropped.
   - P4.9 step 2 (idle inhibit during game mode) ships automatically. SDL games inhibit idle on their own; Wine/Proton and other non-SDL games may not.
8. **Game scope:**
   - Steam tracks a game by its reaper process, not by cgroup.
   - pressure-vessel's bwrap does not unshare the cgroup namespace (`--unshare-cgroup` is not in its default arguments).
   - So P4.3 proceeds: move the tree into the scope, and fall back to today's cpu.weight write when `StartTransientUnit` fails.
9. **Resume:** settings are re-applied unconditionally after resume. The writes are idempotent and the first-original rule keeps the records right, so it does not matter which values survive S3.
10. **Raw cgroup writes vs. daemon-reload:** systemd re-realizes the cgroup attributes of loaded units on `daemon-reload` (including after `nixos-rebuild switch` and Home Manager activation), which can reset a raw `cpu.idle`/`cpu.weight` write. P4.2 therefore uses runtime unit properties (`set-property --runtime`). The raw write stays only as the fallback when the user manager is unreachable.
11. **LACT:** detected automatically (implemented in P0.6). When `lactd.service` is active and `/etc/lact/config.yaml` has `auto_switch_profiles: true` (a field of LACT's `Config`), start.sh leaves the GPU power profile to LACT. `power/control` is still set.

---

## 9. Implementation notes

What was built differs from the plan above in these places. Each was settled while implementing or by the adversarial review of that phase.

### Phase 1

- **Record format v1 has no header.** Each line is detected by its form instead: `FILE<TAB>ORIGINAL<TAB>APPLIED`, or an older `FILE=VALUE`, which is restored unconditionally. A file can hold both forms after an upgrade during a game, and tabs never occur in sysfs paths or values.
- **The desktop record has no kind header.** It stays `UID GID` plus `effect|kded|nice NAME VALUE` lines. `restore_desktop` waits at most 5 s for the lock (`flock -w 5`). If it can't get the lock, it keeps the record for the next run instead of blocking exit.sh's deadline.
- **Deadlines:** start.sh 120 s (it stays for its follow-ups), `--rebase` 120 s, `--resume` 30 s, exit.sh 8 s, notify.sh 5 s. Each is followed by SIGTERM to the hook's group, then SIGKILL 2 s later. While stopping, the daemon raises itself to normal priority, so SCHED_IDLE wake-up delays under game load don't stretch the stop.
- **A rebase stops only an earlier rebase.** The first start.sh and a `--resume` finish their system phase, which a rebase does not repeat. (Review: a launcher that exited during start.sh left the system settings unapplied for the whole session.)
- **Start groups are pinned.** A start.sh leader that ended stays a zombie (it is detected with `waitid(WNOWAIT)`) until game mode ends, so its process-group number can't be reused and signalled by mistake.
- **ExecStopPost (`gameboostd -R exit.sh`) does nothing after a clean stop:** the daemon already ran exit.sh, and anything left is restored at the next start (`Restoring settings left by an earlier run`). After a crash or kill it runs exit.sh with exit.sh's deadline, in a process group of its own. systemd starts `TimeoutStopSec=` over for ExecStopPost, so an unbounded second run could double the stop time.
- **The render marker** is `TID STARTTIME`. exit.sh resets that thread to the default slice (if it still runs) before removing the marker. A restart during the game then never leaves two short-slice threads.
- **Wine prefixes** in the lingering-process cleanup are compared by the directory's device and inode, not by the `WINEPREFIX` string. A process without `WINEPREFIX` that looks like Wine counts as `$HOME/.wine`.
- **Storm mode during EXITING:** a pending rescan no longer forces an immediate wake-up while storm mode is on (it was a busy loop of up to 20 s), and EXITING defers entry only after a scan actually found a game.
- **The VM test** waits for udev to settle first: without KVM, drivers bind minutes into the boot and set `power/control` back to `auto` mid-game, which exit.sh then rightly leaves alone.

### Phase 2

- **Verbs and follow-ups:** `render`, `pageout`, `tree`, `demote`, `reclaim`, `resume`, `ac`, plus `cg:PID` for a game process that started in a cgroup of its own. P2.2 boosts late processes in C, so the `+10/+60 tree` follow-ups were never added. The follow-ups are render at +30 s, pageout at +90 s, and render again at +150 s and +600 s.
- **Order inside one adapt.sh run:** the memory reclaim always runs last. It runs at SCHED_IDLE and stops after 20 s, so an AC change or a cgroup boost that was merged into the same run never waits behind a starved reclaim. Steam's helper pageout also runs at SCHED_IDLE, as it did in start.sh.
- **adapt.sh runs are not pinned groups.** They start no background jobs. When game mode ends, their leader gets SIGTERM, followed by the same SIGKILL escalation as start.sh. Only start.sh's group is pinned, so a long game with many adapt runs can no longer push it out of the group list. (Review: after 8 adapt runs, start.sh's background jobs were no longer stopped before exit.sh.)
- **Exec order:** due checks run in the order the processes were exec'd, so a new game process joins the roots before its children from the same batch are checked against them.
- **Queued verbs run at once:** a verb queued outside the GAME branch (a rebase's `tree`, or a resume or AC change during the grace period) wakes the loop right away instead of waiting for the next follow-up.
- **Game cgroups and boosted cgroups are separate sets** in start.sh (`GAME_CG`, `CG_DONE`), so `demote` or `reclaim` in the same run no longer hides a cgroup that still needs its weight boost.
- **The reclaim marker is cleared by exit.sh,** so each game's first reclaim takes 25%.
- **No `daemonNormalPriorityInGame` switch and no `reclaimBackgroundSlice` option:** settings are automatic (decision 4 keeps the daemon at SCHED_IDLE), and background.slice is frozen during play anyway.
- **AC changes on every machine, through `RUN+=`:** the udev rule runs `systemctl --no-block start gameboost-ac.service`. `SYSTEMD_WANTS` on a change event of an already-present device starts the unit at most once after boot (systemd.device(5)). The unit has no start limit, because USB-C power negotiation sends bursts of change events. On a desktop without a mains supply the rule never fires. The VM test loads `test_power` and toggles AC twice each way.
- **gameboost-hold:** the NameOwnerChanged match is filtered to PPD's name (arg0). When PPD leaves the bus, the profile is no longer queried, because that would D-Bus-activate PPD again after someone stopped it. A PerformanceDegraded value already set when the hold is taken is shown in StatusText. gameboost-status reports a released hold only if the hold was taken during the current game mode.

### Phase 3

- **Notification text:** "MESSAGE: NAME", for example "Switching to performance mode: Dota 2". The "Now tracking" notification on a switch is dropped (decision 2). A hook that can't be executed (exit 127) is reported in a notification, "GameBoost could not run X". Other hook failures go to the journal only.
- **exe= is the game's program, not the first word:** for a reaper it is the launch target after `SteamLaunch AppId=N -- `, past Steam's own wrappers (`steam-launch-wrapper`, `_v2-entry-point`). It ends at the first `.exe`, `.x86_64`, `.x86`, `.i386`, `.AppImage`, `.jar` or `.sh`, because install paths contain spaces ("Hollow Knight/hollow_knight.x86_64"), and only then at the first space. The name keeps only valid UTF-8 and is cut at a character boundary, since notify-send drops a notification whose text is not UTF-8. `gameboostd -t` checks `game=NAME` expectations in `tests/cmdlines.tsv`.
- **The name from Steam** is cut at 64 characters, not bytes, and its `\\` and `\"` escapes are undone. Backslashes are passed literally to notify-send, which would otherwise decode them as escape sequences.
- **Ignored apps:** the built-in list holds well-known non-game Steam apps that stay resident (Wallpaper Engine, Blender, OBS Studio, Krita, Aseprite, Godot, Soundpad, Lossless Scaling); SteamVR is not on it. Lossless Scaling runs beside games, which are still detected by their own processes. There is no ring cache of ignored PIDs: the environment is read only for game hits during a scan, which is already rare. A watched Wine process of an ignored app is dropped from the watch list once it is recognised.
- **Launcher markers** (`LUTRIS_GAME_UUID`, `HEROIC_APP_NAME`) count only for programs outside the system paths, and never for Steam's own programs (`…/ubuntu12_32/`, `…/ubuntu12_64/`). Lutris passes its marker to a Steam client it starts, and the client would otherwise hold game mode for as long as Steam runs (review). During play, a marker game that is not a descendant of the game joins it like a second game.
- **The environment is read once, up to 16 KiB** (P3.3). A variable past that point is not seen.
- **Rename watch back-off:** after a lost-rename burst, `full_scan` doesn't add new watches for 25 s; it queues those processes for a check when the back-off ends. Without this, seeding during the burst re-armed rename events every 250 ms (review). The "Too many thread renames" line is logged at most once a minute.
### Phase 4

- **Unit properties keep their original values** instead of the empty-assignment reset. start.sh records `MANAGER<TAB>UNIT<TAB>PROP<TAB>ORIGINAL` in `/run/gameboost/units` before each `set-property --runtime`, where MANAGER is `system` or the user manager's `UID:GID`. exit.sh sets the first recorded value back; an empty value (`[not set]`) resets the property. An empty assignment would also override a value set in the unit's own configuration. After the restore, exit.sh removes the runtime drop-in `set-property` leaves (`/run/systemd/system.control/UNIT.d/50-PROP.conf`, or `user.control` under the user's runtime directory): it would pin the value against a later change of the unit's configuration until reboot. The value stays applied, and a configuration change comes with the daemon-reload that drops it. A unit that is gone (a closed app's scope) has nothing to restore. The daemon counts `units` as a record left by an earlier run.
- **P4.1 and P4.4** go through these records. `cpu.idle` only counts against a cgroup's siblings, so `CPUWeight=idle` on nix-daemon.service would only demote it against other system services, not the game's user.slice. GameBoost therefore puts nix-daemon in a top-level `builds.slice` (permanently, `Slice=` in default.nix) and sets `CPUWeight=idle` on that slice during play; on a dual-CCD X3D part, nix-daemon and background.slice get `AllowedCPUs=` of the L3 domain with the smaller cache. The X3D part is recognised by a device bound to `amd_x3d_vcache` and exactly two L3 domains of different sizes.
- **P4.2** sets `CPUWeight=idle` on the Thunderbird and qBittorrent units through the user manager. The raw `cpu.weight`/`cpu.idle` write remains the fallback.
- **P4.3** creates the scope synchronously in `boost_tree`, before the renice: one `busctl` call with a 2 s timeout. If a PID ended meanwhile, it retries once with the living ones. Processes already moved, and any `gameboost-game-*.scope`, skip the cgroup weight write; a failure falls back to it. Later processes join at the +30, +150 and +600 s follow-ups (the `scope` verb), or through `cg:PID`, instead of the planned +10 s. A rebase attaches to the scope named in `/run/gameboost/scope`, or creates a new one if it is gone. The scope is created with `Delegate=yes`: systemd refuses `AttachProcessesToUnit` on a non-delegated unit ("Process migration not available on non-delegated units"), so without it nothing could join later. A tree PID already in a `gameboost-game-*.scope` (after a GameBoost restart mid-game) records that scope when none is recorded. When the `scope` verb cannot move a PID, it raises the weight of that PID's cgroup instead. Steam's own scope is no longer a game cgroup once the game has left it, so the memory reclaim now covers Steam's client and web helper too.
- **P4.6 and P4.7 are not shipped.** Both were conditional on an A-B-B-A measurement on the target hardware (direct-reclaim stalls, the game's pgscan under a memory hog), which can't be done in a VM. Without one, a fixed `watermark_scale_factor` or a `MemoryLow` chain is a guess that can cost memory headroom elsewhere.
- **P4.8** applies in start.sh and in the daemon's boost of late processes. A desktop session's processes don't start at 0: user@.service sets `OOMScoreAdjust=100`, and a user manager gives its units 200 by default. So the inherited defaults 0, 100 and 200 are lowered by 99 (to -99, 1 and 101); other values, Chromium's and CEF's, are left alone. 99 rather than 100 keeps a lowered value out of the defaults, so a process that inherits it from the game is not lowered again.
- **P4.9:** `gameboost-inhibit@UID.service` is started for any game user with uid ≥ 1000 on every desktop, not only Plasma: both interfaces are freedesktop standards. When neither is offered (or there is no session bus), it reports that and ends cleanly. It sends READY=1 before asking the desktop, so the start never fails or times out on a slow session, and no unit is left failed.
- **P4.10:** both targets conflict with each other. Starting game.target stops idle.target and with it cups.socket and cups.service (`PartOf`). exit.sh starts idle.target right after stopping the hold, before the restores, and also whenever game.target is still active with no record left. `start_cups` stays only for a record left by an older start.sh. `RefuseManualStart` is not set, because start.sh itself starts the target through systemctl. idle.target is not wanted by multi-user.target: `nixos-rebuild switch` starts every active target again, which would pull idle.target in and stop game.target mid-game. gameboost.service starts it at boot (`ExecStartPre`), and cups.socket is wanted only by it, not by sockets.target, for the same reason. idle.target also wants upstream's `cups.path`, which NixOS doesn't enable: it starts cupsd again after the game when a job was left pending (cupsd's keepalive file). cups.path is `PartOf` idle.target, since it would start cupsd during the game.

### Phase 5

- **P5.1:** start.sh warns (`<4>`) when power-profiles-daemon refuses the hold (and falls back to sysfs), and when gameboost-pmqos fails to start. The PM QoS start now waits for the result in a background job, since the helper's start can take up to its 5 s timeout.
- **P5.2:** the session line is `gameboost: game mode: N min; stalled: cpu …, memory …, io … ms; swap in/out … MiB; now: k10temp … C, amdgpu … C`. It has no cgroup fields: by the time exit.sh runs, the game has ended and its scope is usually gone. The daemon doesn't read `memory.peak` either.
- **P5.3:** gameboost-status opens the flag once, so a game ending mid-call reads as "no game running" instead of failing. It adds background.slice's freezer state, the desktop record, the game scope, the unit-property records and game.target. exit.sh keeps the records of the last restore in `state.last`; `gameboost-status --verify` compares each restored file with the value it was restored to, lists those that changed since, and exits 1 (2 while a game runs). No `--json`: nothing consumes it.
- **P5.4 is not shipped.** Every record type already restores idempotently and is written before its change (state, units, desktop, render, frozen; cups only for old records), and exit.sh restores in one fixed order, now documented above its `main`. Moving everything into a single journal would migrate every writer at once for no change in behaviour, at medium risk on the restore path.
- **P5.5 measures its own memory, not all of Pss:** Pss includes a share of glibc's code pages, which depends on how many processes map glibc. In the test VM that share alone is several hundred KB (Pss 742 KB in total), while on a desktop with hundreds of processes it is a few KB. Its own memory measured about 600 KB in the VM after the test's games (Rss 2.5 MB): about 100 KB of static tables, 40 KB of stack, and a heap that holds the compiled patterns. glibc's regex compiles each alternative lazily, so a game's first match grows the heap by about 160 KB. Freeing the compiled patterns after a game and `malloc_trim` gave back little (the heap stays fragmented by the long-lived allocations between them), so they stay compiled, and the test checks for growth instead of a tight absolute budget. "With the timers stopped" stops the timer units themselves: stopping timers.target leaves them running.
- **P5.5** covers the idle part in the VM test: over 30 s with background-work and the timers stopped, at most 6 wake-ups (the test's own commands exec processes). It also checks the daemon's own memory, `Pss_Anon` ≤ 1 MB, and that one more game adds at most 64 KB to it (a leak per game would show there), at most 8 fds, only gameboostd in the service's cgroup, and for 300 execs about one wake-up per batch, with at most 3 in the 5 s after. The in-game budget isn't checked: the follow-ups and the exec batches of the test's own commands make its count depend on timing.
