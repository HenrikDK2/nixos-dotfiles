/* gameboostd: event-driven game detector for GameBoost.
 *
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] [-X REAPER_EXCLUDE_ERE]
 *              [-I APPID,...] [-e VAR,...] [-E VAR,...] -d SCRIPT_DIR [-f FLAG_FILE]
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] -1     one scan, print matches
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] -n     validate patterns, exit
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] -t     classify stdin lines
 *   gameboostd -R PROGRAM [ARG...]                 ExecStopPost: run PROGRAM
 *                                                  (exit.sh) unless the daemon
 *                                                  stopped cleanly
 *
 * Instead of reading every /proc/PID/cmdline on a timer, it subscribes to the
 * kernel's exec events (netlink proc connector) and only looks at processes
 * that just started a new program. While a game runs it tracks the game with
 * a pidfd, and the exec events, read in batches, bring the processes the game
 * starts later, which it boosts itself (see "During play"). A Wine process is
 * re-checked when it renames itself to the game's .exe (rename events are
 * requested only while such a process is pending, never during play).
 *
 * Hooks in SCRIPT_DIR, each in a process group of its own and bounded by a
 * deadline: start.sh PID... when game mode starts, adapt.sh VERB... -- PID...
 * for changes during the game (follow-ups, another game taking over, memory
 * pressure, resume, AC changes), exit.sh when it ends, notify.sh MESSAGE for
 * both. Game mode ends GRACE_MS after the last game, so
 * a launcher handing over to its game is no mode switch, and exit.sh never
 * runs alongside start.sh (states: see "State" below).
 *
 * Fallbacks: no proc connector (e.g. non-root, container) -> full scan every
 * FALLBACK_MS; no pidfd_open (< Linux 5.3) -> kill(pid, 0) every FALLBACK_MS.
 *
 * Besides the command line: -I lists Steam apps that are not games (their
 * launches match like any Steam launch), and -e/-E environment variables that
 * mark a game launch the command line doesn't show (see "Identity").
 *
 * Matching: each top-level alternative of the ERE is compiled separately and
 * lazily, and gated by a literal it must contain (memmem). glibc builds its
 * DFA lazily during regexec, which costs 40-130 us per line on a cold
 * one-big-alternation regex; small per-alternative regexes avoid most of it.
 */
#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <linux/cn_proc.h>
#include <linux/connector.h>
#include <linux/netlink.h>
#include <poll.h>
#include <regex.h>
#include <sched.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/signalfd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef SYS_close_range
#define SYS_close_range 436
#endif
#ifndef SYS_pidfd_open
#define SYS_pidfd_open 434
#endif
#ifndef SYS_ioprio_set
#define SYS_ioprio_set 251 /* x86_64 */
#endif

#define CMD_MAX 4096          /* bytes of cmdline examined, as before */
#define FIRST_CHECK_MS 1000   /* exec -> first cmdline read */
#define FALLBACK_MS 20000     /* poll interval when events are unavailable */
#define MAX_PENDING 1024

/* Storm mode. Handling one exec event costs ~1.3 us; a full scan ~5 ms, so
 * polling every 20 s equals ~190 events/s. Above that rate (builds, scripts
 * in loops) polling is cheaper: unsubscribe, which also stops the kernel from
 * generating the events, and scan every FALLBACK_MS until things calm down. */
#define STORM_BATCH 400        /* events in one ~1-2 s batch */
#define STORM_WINDOW_MS 20000
#define STORM_EVENTS 4000      /* events per window (~200/s sustained) */
#define MAX_FOUND 256
#define MIN_LIT 3
#define CLOSE_BATCH 128

/* Wine rewrites a process's argv to the Windows command line in place and
 * then names the process after the .exe (prctl PR_SET_NAME), which the
 * kernel reports as a COMM event. A process whose cmdline still mentions wine
 * at its first check is watched for that rename for up to WATCH_MS (a first
 * wineboot of a prefix can take a while), and re-checked the moment it
 * happens. The window counts from that first check and is never extended:
 * after it, the process only gets one last check. COMM events are only requested while something is watched: every
 * named thread on the system produces one. */
#define WATCH_MAX 64
#define WATCH_MS 120000
#define WATCH_POLL_MS 250 /* read queued renames in batches, not one by one */
#define WATCH_FULL_RETRY_MS 25000 /* watch list full: one late re-check */

/* ------------------------------------------------------------------------- */
/* Pattern sets                                                               */
/* ------------------------------------------------------------------------- */

struct alt {
  char *pat;       /* this alternative alone, NUL-terminated */
  const char *lit; /* literal every match contains, or NULL */
  size_t litn;
  size_t anc; /* index in lit of its least common byte (memchr anchor) */
  char *seq;  /* or: pat is a plain sequence, matched without a regex */
  size_t seqn, seqanc;
  int compiled;
  regex_t re;
};

struct altset {
  struct alt *v;
  int n;
};

static struct altset games, excls;

/* Steam's reaper ("…/reaper SteamLaunch AppId=N -- TARGET…") lives for the
 * whole game session, so a reaper match is the best process to track. Its
 * command line holds the launch target too, and the general exclusions are
 * written for single programs: a target that is a launcher (Fallout4Launcher
 * .exe) would veto the whole session. With -X, reapers are checked against
 * that smaller set instead. */
static struct altset rexcls;
static int have_rexcls;

static int is_reaper(const char *s, size_t n) {
  const char *sp = memchr(s, ' ', n);
  if (!sp)
    return 0;
  size_t first = (size_t)(sp - s);
  static const char tail[] = "reaper SteamLaunch ";
  size_t tl = sizeof tail - 1;
  /* argv[0] ends in "reaper" (bare or after '/'), then "SteamLaunch ". */
  if (first < 6 || n < first + 13)
    return 0;
  const char *b = sp - 6;
  return (b == s || b[-1] == '/') && !memcmp(b, tail, tl);
}

/* p -> '[': returns the closing ']' of the bracket expression, or NULL. */
static const char *skip_bracket(const char *p) {
  ++p;
  if (*p == '^')
    ++p;
  if (*p == ']')
    ++p;
  for (; *p; ++p) {
    if (*p == '[' && (p[1] == ':' || p[1] == '.' || p[1] == '=')) {
      char t = p[1];
      for (p += 2; *p && !(*p == t && p[1] == ']'); ++p)
        ;
      if (!*p)
        return NULL;
      ++p;
    } else if (*p == ']') {
      return p;
    }
  }
  return NULL;
}

/* Longest literal run that any match of the single alternative `re` must
 * contain. Returns 0 (no prefilter) when unsure. `pool` has strlen(re)+1. */
static int extract_literal(const char *re, char *pool, const char **lit,
                           size_t *litn) {
  size_t run = 0, runn = 0, best = 0, bestn = 0;
  int depth = 0;

#define END_RUN()                                                              \
  do {                                                                         \
    if (runn > bestn)                                                          \
      best = run, bestn = runn;                                                \
    run += runn;                                                               \
    runn = 0;                                                                  \
  } while (0)

  for (const char *p = re; *p; ++p) {
    char c = *p;

    if (depth > 0) { /* inside a group: nothing in it is required */
      if (c == '\\') {
        if (!*++p)
          return 0;
      } else if (c == '[') {
        if (!(p = skip_bracket(p)))
          return 0;
      } else if (c == '(') {
        ++depth;
      } else if (c == ')') {
        --depth;
      }
      continue;
    }

    switch (c) {
    case '\\':
      if (!*++p)
        return 0;
      /* Only escaped punctuation is a plain literal (\w \b \< ... are not). */
      if (strchr(".\\/-+*?[](){}|^$ :_,=@#%&!~\";", *p))
        pool[run + runn++] = *p;
      else
        END_RUN();
      break;
    case '[':
      END_RUN();
      if (!(p = skip_bracket(p)))
        return 0;
      break;
    case '(':
      END_RUN();
      depth = 1;
      break;
    case ')':
    case '|':
      return 0;
    case '.':
    case '^':
    case '$':
    case '+':
      END_RUN();
      break;
    case '*':
    case '?':
    case '{':
      if (runn) /* the quantified atom is optional: not required */
        --runn;
      END_RUN();
      if (c == '{') {
        for (++p; *p && *p != '}'; ++p)
          if ((*p < '0' || *p > '9') && *p != ',')
            return 0;
        if (!*p)
          return 0;
      }
      break;
    default:
      pool[run + runn++] = c;
    }
  }
  END_RUN();
#undef END_RUN

  if (depth || bestn < MIN_LIT)
    return 0;
  *lit = pool + best;
  *litn = bestn;
  return 1;
}

/* How common byte c is in command lines (lower = rarer). Nix store hashes
 * use digits and most lowercase letters, but never e, o, t or u; capitals
 * and punctuation other than path/option separators are rare. */
static int byte_rank(unsigned char c) {
  static const char lower[] = "zqjxkvbgpwyfmculdhrsnioate"; /* rarest first */
  if (c >= 'A' && c <= 'Z')
    return 1;
  if (c >= '0' && c <= '9')
    return 3;
  if (c >= 'a' && c <= 'z')
    return 4 + (int)(strchr(lower, c) - lower);
  if (strchr("/-._ ", c))
    return 40;
  return 2;
}

static size_t pick_anchor(const char *lit, size_t n) {
  size_t best = 0;
  for (size_t i = 1; i < n; ++i)
    if (byte_rank((unsigned char)lit[i]) < byte_rank((unsigned char)lit[best]))
      best = i;
  return best;
}

/* memmem(s, n, a->lit, a->litn) != NULL, found by memchr() on the anchor
 * byte: few candidate positions, each confirmed with memcmp() once one more
 * byte (first or last) matches inline, which rules out most of them. */
static int has_lit(const char *s, size_t n, const struct alt *a) {
  size_t k = a->anc, ln = a->litn, j = k ? 0 : ln - 1;
  if (n < ln)
    return 0;
  const char *p = s + k, *last = s + (n - ln) + k; /* anchor positions */
  while (p <= last && (p = memchr(p, a->lit[k], (size_t)(last - p) + 1))) {
    const char *c = p - k; /* candidate start */
    if (c[j] == a->lit[j] && !memcmp(c, a->lit, ln))
      return 1;
    ++p;
  }
  return 0;
}

/* "wine" in a command line; 'w' is its least common byte. */
static const struct alt wine_lit = {.lit = "wine", .litn = 4, .anc = 0};

/* Patterns that are only literal bytes and [/\] (what main.sh makes of a
 * plain path fragment) are matched directly: besides regexec() time, this
 * saves the regex's lazily built DFA, ~2 KB per state and one state per
 * byte here, kept for the daemon's lifetime. seq holds the bytes, 0 for
 * [/\] (a cmdline has no NULs). Returns 0 if re is anything else. */
static int split_seq(const char *re, char *seq, size_t *seqn) {
  size_t n = 0;
  for (const char *p = re; *p; ++p) {
    if (*p == '\\' && p[1] && strchr(".\\/-+*?[](){}|^$ :_,=@#%&!~\";", p[1]))
      seq[n++] = *++p;
    else if (!strncmp(p, "[/\\]", 4) || !strncmp(p, "[\\/]", 4))
      seq[n++] = 0, p += 3;
    else if (strchr("\\.[]()*+?{}|^$", *p))
      return 0;
    else
      seq[n++] = *p;
  }
  *seqn = n;
  return 1;
}

static int has_seq(const char *s, size_t n, const struct alt *a) {
  size_t k = a->seqanc, ln = a->seqn;
  if (n < ln)
    return 0;
  const char *p = s + k, *last = s + (n - ln) + k; /* anchor positions */
  while (p <= last && (p = memchr(p, a->seq[k], (size_t)(last - p) + 1))) {
    const char *c = p - k; /* candidate start */
    size_t i = 0;
    for (; i < ln; ++i)
      if (a->seq[i] ? c[i] != a->seq[i] : c[i] != '/' && c[i] != '\\')
        break;
    if (i == ln)
      return 1;
    ++p;
  }
  return 0;
}

static void *xalloc(void *p) {
  if (!p) {
    (void)!write(2, "gameboostd: out of memory\n", 26);
    _exit(1);
  }
  return p;
}

/* Split an ERE at its top-level '|' into separately compiled alternatives. */
static int split_alts(const char *re, struct altset *set) {
  int cap = 8;
  const char *start = re;
  int depth = 0;

  set->v = xalloc(calloc(cap, sizeof *set->v));
  set->n = 0;

  for (const char *p = re;; ++p) {
    if (*p == '\\' && p[1]) {
      ++p;
      continue;
    }
    if (*p == '[') {
      const char *q = skip_bracket(p);
      if (q) {
        p = q;
        continue;
      }
    }
    if (*p == '(')
      ++depth;
    else if (*p == ')')
      --depth;

    if (*p == '\0' || (*p == '|' && depth == 0)) {
      size_t len = (size_t)(p - start);
      if (set->n == cap)
        set->v = xalloc(realloc(set->v, (cap *= 2) * sizeof *set->v));
      struct alt *a = &set->v[set->n++];
      memset(a, 0, sizeof *a);
      a->pat = xalloc(strndup(start, len));
      char *pool = xalloc(malloc(len + 1));
      if (!extract_literal(a->pat, pool, &a->lit, &a->litn)) {
        free(pool);
        a->lit = NULL;
      } else {
        a->anc = pick_anchor(a->lit, a->litn);
        char *seq = xalloc(malloc(len + 1));
        if (split_seq(a->pat, seq, &a->seqn)) {
          a->seq = seq; /* anchor: the literal's, located in seq */
          a->seqanc = (size_t)((char *)memmem(seq, a->seqn, a->lit, a->litn) -
                               seq) + a->anc;
        } else {
          free(seq);
        }
      }
      if (!*p)
        break;
      start = p + 1;
    }
  }
  return set->n;
}

static int compile_alt(struct alt *a) {
  if (!a->compiled) {
    if (regcomp(&a->re, a->pat, REG_EXTENDED | REG_NOSUB))
      return -1;
    a->compiled = 1;
  }
  return 0;
}

static int set_matches(struct altset *set, const char *s, size_t n) {
  for (int i = 0; i < set->n; ++i) {
    struct alt *a = &set->v[i];
    if (a->seq ? !has_seq(s, n, a) : a->lit && !has_lit(s, n, a))
      continue;
    if (a->seq)
      return 1;
    if (compile_alt(a))
      _exit(2); /* validated at startup; cannot happen */
    if (!regexec(&a->re, s, 0, NULL, 0))
      return 1;
  }
  return 0;
}

/* ------------------------------------------------------------------------- */
/* /proc access                                                              */
/* ------------------------------------------------------------------------- */

static int procfd = -1;
static pid_t self;

/* Read /proc/PID/cmdline into buf as one line: NULs/newlines become spaces,
 * surrounding blanks trimmed (like `read -r pid cmdline`). Returns length or
 * -1 if the process is gone. *fdp receives the open fd (caller closes). */
static ssize_t read_cmdline_fd(const char *pid, char *buf, char **out,
                               int *fdp) {
  char path[32];
  size_t pl = strlen(pid);

  memcpy(path, pid, pl);
  memcpy(path + pl, "/cmdline", 9);

  int fd = openat(procfd, path, O_RDONLY | O_CLOEXEC);
  *fdp = fd;
  if (fd < 0)
    return -1;

  ssize_t n;
  do
    n = read(fd, buf, CMD_MAX - 1);
  while (n < 0 && errno == EINTR);
  if (n < 0)
    return -1;

  /* memchr() skips the bytes in between many at a time; NULs are one per
   * argument and newlines are rare. */
  char *s = buf, *e = buf + n;
  for (char *p = buf; (p = memchr(p, '\0', (size_t)(e - p))); ++p)
    *p = ' ';
  for (char *p = buf; (p = memchr(p, '\n', (size_t)(e - p))); ++p)
    *p = ' ';

  while (s < e && (*s == ' ' || *s == '\t'))
    ++s;
  while (e > s && (e[-1] == ' ' || e[-1] == '\t'))
    --e;
  *e = '\0';
  *out = s;
  return e - s;
}

static struct altset *excl_for(const char *cmd, size_t n) {
  return have_rexcls && is_reaper(cmd, n) ? &rexcls : &excls;
}

static int is_game(const char *cmd, size_t n) {
  return set_matches(&games, cmd, n) && !set_matches(excl_for(cmd, n), cmd, n);
}

static ssize_t read_cmdline(pid_t pid, char *buf, char **out) {
  char p[16], *q = p + sizeof p; /* "%d" of pid, built from the end */
  unsigned v = pid < 0 ? -(unsigned)pid : (unsigned)pid;
  int fd;
  *--q = '\0';
  do
    *--q = (char)('0' + v % 10);
  while (v /= 10);
  if (pid < 0)
    *--q = '-';
  ssize_t n = read_cmdline_fd(q, buf, out, &fd);
  if (fd >= 0)
    close(fd);
  return n;
}

/* ------------------------------------------------------------------------- */
/* Identity, non-game apps and launch markers                                */
/* ------------------------------------------------------------------------- */

#define ENV_MAX (16 * 1024) /* bytes of /proc/PID/environ examined */
#define EXE_MAX 64

/* N of the first "AppId=N" (Steam's reaper), or 0. 64-bit: the ids of
 * non-Steam shortcuts are. */
static uint64_t appid_in(const char *s, size_t n) {
  static const char key[] = "AppId=";
  const char *p = memmem(s, n, key, sizeof key - 1), *e = s + n;
  uint64_t v = 0;
  if (!p)
    return 0;
  for (p += sizeof key - 1; p < e && *p >= '0' && *p <= '9'; ++p) {
    unsigned d = (unsigned)(*p - '0');
    if (v > (UINT64_MAX - d) / 10)
      return 0;
    v = v * 10 + d;
  }
  return v;
}

/* /proc/PID/environ, one read of at most ENV_MAX - 1 bytes, NUL-terminated.
 * Returns its length, or -1. */
static ssize_t read_environ(pid_t pid, char *buf) {
  char path[32];
  snprintf(path, sizeof path, "%d/environ", (int)pid);
  int fd = openat(procfd, path, O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return -1;
  ssize_t n;
  do
    n = read(fd, buf, ENV_MAX - 1);
  while (n < 0 && errno == EINTR);
  close(fd);
  if (n < 0)
    return -1;
  buf[n] = '\0';
  return n;
}

/* The value of the variable NAME= (nl bytes with the '=') in an environ
 * block, or NULL. */
static const char *env_value(const char *env, size_t n, const char *name,
                             size_t nl) {
  for (const char *p = env; p < env + n; p += strlen(p) + 1)
    if (!strncmp(p, name, nl))
      return p + nl;
  return NULL;
}

/* SteamGameId from PID's environment: set for the whole launch tree of a
 * Steam game, non-Steam shortcuts included. 0 if unset. */
static uint64_t steam_game_id(pid_t pid) {
  static char env[ENV_MAX];
  static const char key[] = "SteamGameId=";
  ssize_t n = read_environ(pid, env);
  const char *v = n > 0 ? env_value(env, (size_t)n, key, sizeof key - 1) : NULL;
  if (!v)
    return 0;
  char tmp[sizeof key + 24];
  snprintf(tmp, sizeof tmp, "AppId=%.21s", v);
  return appid_in(tmp, strlen(tmp));
}

/* P..E ends with SUF (case-insensitive ASCII), followed by a space or the
 * end of the command line. */
static int ends_name(const char *p, const char *e, const char *suf) {
  size_t l = strlen(suf);
  if ((size_t)(e - p) < l || (p + l < e && p[l] != ' '))
    return 0;
  for (size_t i = 0; i < l; ++i) {
    char c = p[i] >= 'A' && p[i] <= 'Z' ? (char)(p[i] | 32) : p[i];
    if (c != suf[i])
      return 0;
  }
  return 1;
}

/* S..E's program (up to the first space) is one of Steam's launch wrappers,
 * whose own target follows the next " -- ". */
static int launch_wrapper(const char *s, const char *e) {
  const char *sp = memchr(s, ' ', (size_t)(e - s)), *b;
  if (!sp)
    return 0;
  for (b = sp; b > s && b[-1] != '/'; --b)
    ;
  size_t l = (size_t)(sp - b);
  return (l == 20 && !memcmp(b, "steam-launch-wrapper", 20)) ||
         (l == 15 && !memcmp(b, "_v2-entry-point", 15));
}

/* Length of the valid UTF-8 sequence at P (at most N bytes), 0 if invalid. */
static size_t utf8_len(const unsigned char *p, size_t n) {
  size_t l = p[0] < 0x80 ? 1 : p[0] >= 0xc2 && p[0] < 0xe0 ? 2
             : p[0] >= 0xe0 && p[0] < 0xf0                ? 3
             : p[0] >= 0xf0 && p[0] < 0xf5                ? 4
                                                          : 0;
  if (!l || l > n)
    return 0;
  for (size_t i = 1; i < l; ++i)
    if ((p[i] & 0xc0) != 0x80)
      return 0;
  return l;
}

/* What the status and the notification call a game Steam has no name for:
 * the basename of the game's program: for Steam's reaper its launch target
 * (after "SteamLaunch AppId=N -- " and any of Steam's own wrappers), ending
 * at the first Windows .exe or native game suffix (install paths have
 * spaces), else at the first space. Valid UTF-8 only (notify-send drops
 * anything else), no control bytes or '=', at most EXE_MAX bytes, cut at a
 * character boundary. */
static void exe_name(const char *cmd, size_t n, char *out) {
  static const char *const sufs[] = {".exe", ".x86_64", ".x86", ".i386",
                                     ".appimage", ".jar", ".sh"};
  const char *s = cmd, *e = cmd + n, *end = NULL, *b, *p;
  if (is_reaper(cmd, n) && (p = memmem(cmd, n, " -- ", 4)))
    s = p + 4;
  while (launch_wrapper(s, e) && (p = memmem(s, (size_t)(e - s), " -- ", 4)))
    s = p + 4;
  for (p = s; p < e && !end; ++p)
    if (*p == '.')
      for (size_t i = 0; i < sizeof sufs / sizeof *sufs && !end; ++i)
        if (ends_name(p, e, sufs[i]))
          end = p + strlen(sufs[i]);
  if (!end) {
    size_t rest = e > s ? (size_t)(e - s) : 0;
    if (!(end = memchr(s, ' ', rest)))
      end = e;
  }
  for (b = end; b > s && b[-1] != '/' && b[-1] != '\\'; --b)
    ;
  size_t o = 0;
  while (b < end) {
    size_t l = utf8_len((const unsigned char *)b, (size_t)(end - b));
    if (!l) { /* not UTF-8: skipped */
      ++b;
      continue;
    }
    if (o + l > EXE_MAX)
      break;
    if (l > 1 || (*b >= 0x20 && *b != 0x7f && *b != '='))
      memcpy(out + o, b, l), o += l;
    b += l;
  }
  out[o] = '\0';
}

/* -I: Steam apps that are not games (wallpapers, editors, overlays), whose
 * launches match the game patterns like any Steam launch. Sorted for
 * bsearch. */
static uint64_t *ignored_ids;
static size_t nignored;

static int cmp_u64(const void *a, const void *b) {
  uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
  return (x > y) - (x < y);
}

static int parse_ids(const char *list) {
  for (const char *p = list; *p;) {
    char *end;
    errno = 0;
    unsigned long long v = strtoull(p, &end, 10);
    if (end == p || errno || (*end && *end != ','))
      return -1;
    ignored_ids = xalloc(realloc(ignored_ids, (nignored + 1) * sizeof *ignored_ids));
    ignored_ids[nignored++] = v;
    p = *end ? end + 1 : end;
  }
  qsort(ignored_ids, nignored, sizeof *ignored_ids, cmp_u64);
  return 0;
}

static int is_ignored_id(uint64_t id) {
  return id && nignored &&
         bsearch(&id, ignored_ids, nignored, sizeof id, cmp_u64);
}

/* A game hit that is one of those apps: the AppId on its command line, else
 * SteamGameId in its environment (the Proton .exe child of an ignored app
 * has no AppId= of its own). */
static int ignored_app(pid_t pid, const char *cmd, size_t n) {
  if (!nignored)
    return 0;
  uint64_t id = appid_in(cmd, n);
  return is_ignored_id(id ? id : steam_game_id(pid));
}

/* -e NAME,... / -E NAME,...: environment variables that mark a game launch
 * the command line doesn't show. -e: set at all (Lutris's LUTRIS_GAME_UUID,
 * Heroic's HEROIC_APP_NAME); -E: its value must be a game by the patterns
 * (APPIMAGE, the .AppImage file: AppRun replaces itself by exec, so the
 * game's own command line is the unpacked binary's). */
#define MARKERS_MAX 16
static struct {
  char name[64]; /* "NAME=" */
  size_t len;
  int value;
} markers[MARKERS_MAX];
static int nmarkers;

static int add_markers(const char *list, int value) {
  for (const char *p = list; *p;) {
    size_t l = strcspn(p, ",");
    if (!l || l > sizeof markers[0].name - 2 || nmarkers == MARKERS_MAX)
      return -1;
    memcpy(markers[nmarkers].name, p, l);
    markers[nmarkers].name[l] = '=';
    markers[nmarkers].name[l + 1] = '\0';
    markers[nmarkers].len = l + 1;
    markers[nmarkers].value = value;
    ++nmarkers;
    p += l;
    if (*p)
      ++p;
  }
  return 0;
}

/* The program is not one of the system's own: not in the store, the system
 * profile, the setuid wrappers or /usr. Keeps store builds, Steam's
 * pressure-vessel and bwrap off the environ reads. */
static int exe_outside_system(pid_t pid) {
  static const char *const sys[] = {"/nix/store/", "/run/current-system/",
                                    "/run/wrappers/", "/usr/"};
  char path[32], t[256];
  snprintf(path, sizeof path, "%d/exe", (int)pid);
  ssize_t n = readlinkat(procfd, path, t, sizeof t - 1);
  if (n <= 0)
    return 0;
  t[n] = '\0';
  for (size_t i = 0; i < sizeof sys / sizeof *sys; ++i)
    if (!strncmp(t, sys[i], strlen(sys[i])))
      return 0;
  return 1;
}

/* Steam's own programs (the client, its web helper, the overlay, the launch
 * wrappers in ubuntu12_32/64): a launcher marker reaches them when a
 * launcher starts a game through Steam, and they live on after the game. */
static int steam_client(const char *cmd, size_t n) {
  const char *sp = memchr(cmd, ' ', n);
  size_t a0 = sp ? (size_t)(sp - cmd) : n;
  return memmem(cmd, a0, "/ubuntu12_32/", 13) ||
         memmem(cmd, a0, "/ubuntu12_64/", 13);
}

/* A process whose command line is no game but whose environment carries a
 * marker (subject to the exclusions all the same; never Steam's own). */
static int marker_hit(pid_t pid, const char *cmd, size_t n) {
  static char env[ENV_MAX];
  if (!nmarkers || !exe_outside_system(pid))
    return 0;
  ssize_t en = read_environ(pid, env);
  if (en <= 0)
    return 0;
  int hit = 0;
  for (int i = 0; i < nmarkers && !hit; ++i) {
    const char *v =
        env_value(env, (size_t)en, markers[i].name, markers[i].len);
    if (v && *v)
      hit = markers[i].value ? is_game(v, strlen(v)) : 1;
  }
  return hit && !set_matches(excl_for(cmd, n), cmd, n) &&
         !ignored_app(pid, cmd, n) && !steam_client(cmd, n);
}

/* Close fds lo..lo+*pending-1 with one close_range() (Linux 5.9+). The fds
 * are contiguous: openat() returns the lowest free fd and nothing else opens
 * files during a scan; a gap just starts a new batch. */
static void flush_closes(int lo, int *pending, int *use_close_range) {
  if (!*pending)
    return;
  if (!*use_close_range || syscall(SYS_close_range, lo, lo + *pending - 1, 0)) {
    *use_close_range = 0; /* ENOSYS / seccomp: plain close from now on */
    for (int i = lo; i < lo + *pending; ++i)
      close(i);
  }
  *pending = 0;
}

struct found {
  pid_t pid[MAX_FOUND];
  int n;
  char first_cmd[CMD_MAX];
  uint64_t appid;     /* Steam AppId (or shortcut id), 0 if none */
  char exe[EXE_MAX + 1];
  int exe_reaper;     /* exe came from a reaper's launch target */
};

static void seed_watch(pid_t pid, const char *cmd, size_t n);
static ssize_t read_proc(pid_t pid, const char *name, char *buf, size_t n);

/* Every running process that is a game. Single-threaded on purpose: this runs
 * at idle priority where wall time doesn't matter, and threads cost more total
 * CPU (measured: 6.1 ms vs 6.9-8.0 ms per scan at ~950 processes). */
static unsigned long stat_scans;

static void full_scan(struct found *f, int print) {
  static char dirbuf[32 * 1024];
  static char buf[CMD_MAX];
  int lo = -1, pending = 0;
  int use_close_range = 1;

  f->n = 0;
  f->appid = 0;
  f->exe[0] = '\0';
  f->exe_reaper = 0;
  ++stat_scans;
  lseek(procfd, 0, SEEK_SET);

  for (;;) {
    long nread = syscall(SYS_getdents64, procfd, dirbuf, sizeof dirbuf);
    if (nread <= 0) {
      if (nread < 0 && errno == EINTR)
        continue;
      break;
    }
    for (long pos = 0; pos < nread;) {
      struct {
        uint64_t ino;
        int64_t off;
        unsigned short reclen;
        unsigned char type;
        char name[];
      } *e = (void *)(dirbuf + pos);
      pos += e->reclen;

      const char *s = e->name, *end = s;
      if (*s < '1' || *s > '9')
        continue;
      long pid = 0; /* digits past the 9th are left for *end: skipped */
      for (; *end >= '0' && *end <= '9' && pid < 100000000; ++end)
        pid = pid * 10 + (*end - '0');
      if (*end || pid == self)
        continue;

      char *cmd;
      int fd;
      ssize_t n = read_cmdline_fd(s, buf, &cmd, &fd);

      /* Batch closes into one close_range() while fds stay contiguous. */
      if (fd >= 0) {
        if (!use_close_range) {
          close(fd);
        } else {
          if (pending && fd != lo + pending) /* gap: flush, start anew */
            flush_closes(lo, &pending, &use_close_range);
          if (!pending)
            lo = fd;
          if (++pending >= CLOSE_BATCH)
            flush_closes(lo, &pending, &use_close_range);
        }
      }

      if (n <= 0)
        continue;
      if (is_game(cmd, (size_t)n)) {
        if (ignored_app((pid_t)pid, cmd, (size_t)n))
          continue;
      } else {
        if (!print)
          seed_watch((pid_t)pid, cmd, (size_t)n);
        if (!marker_hit((pid_t)pid, cmd, (size_t)n))
          continue;
      }

      if (print)
        printf("%ld\t%s\n", pid, cmd);
      if (f->n == 0)
        snprintf(f->first_cmd, sizeof f->first_cmd, "%s", cmd);
      if (!f->appid)
        f->appid = appid_in(cmd, (size_t)n);
      int reaper = is_reaper(cmd, (size_t)n);
      if (!f->exe[0] || (f->exe_reaper && !reaper)) {
        exe_name(cmd, (size_t)n, f->exe);
        f->exe_reaper = reaper;
      }
      if (f->n < MAX_FOUND)
        f->pid[f->n++] = (pid_t)pid;
    }
  }

  flush_closes(lo, &pending, &use_close_range);
  if (f->n && !f->appid)
    f->appid = steam_game_id(f->pid[0]);
}

/* ------------------------------------------------------------------------- */
/* Proc connector                                                            */
/* ------------------------------------------------------------------------- */

/* mask: event types to receive (6.6+; older kernels drop this 8-byte form). */
static int cn_control(int sock, enum proc_cn_mcast_op op, unsigned mask) {
  struct __attribute__((packed)) {
    struct nlmsghdr nl;
    struct cn_msg cn;
    struct proc_input in;
  } m;

  memset(&m, 0, sizeof m);
  m.nl.nlmsg_len = sizeof m;
  m.nl.nlmsg_type = NLMSG_DONE;
  m.cn.id.idx = CN_IDX_PROC;
  m.cn.id.val = CN_VAL_PROC;
  m.cn.len = sizeof m.in;
  m.in.mcast_op = op;
  m.in.event_type = mask;
  return send(sock, &m, sizeof m, 0) == sizeof m ? 0 : -1;
}

static int cn_open(void) {
  int s = socket(AF_NETLINK, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK,
                 NETLINK_CONNECTOR);
  if (s < 0)
    return -1;

  struct sockaddr_nl a = {.nl_family = AF_NETLINK, .nl_groups = CN_IDX_PROC};
  int rcv = 1 << 20; /* room for ~2 s of exec bursts; overflow -> full scan */

  /* Needs CAP_NET_ADMIN; without it the default buffer overflows sooner and
   * bursts fall back to a full scan, which is slower but still correct. */
  if (setsockopt(s, SOL_SOCKET, SO_RCVBUFFORCE, &rcv, sizeof rcv))
    fprintf(stderr, "gameboostd: SO_RCVBUFFORCE: %s (small event buffer)\n",
            strerror(errno));
  if (bind(s, (void *)&a, sizeof a) ||
      cn_control(s, PROC_CN_MCAST_LISTEN, PROC_EVENT_EXEC)) {
    close(s);
    return -1;
  }
  return s;
}

/* ------------------------------------------------------------------------- */
/* State                                                                     */
/* ------------------------------------------------------------------------- */

/* IDLE: watching for a game. GAME: one is tracked (pidfd), no exec events.
 * GRACE: the tracked game and every other game ended less than GRACE_MS ago;
 * game mode and all its settings stay, so a launcher handing over to the game
 * or a game restarting itself is not a mode switch. EXITING: exit.sh is
 * restoring; a game found meanwhile is entered once it is done, so start.sh
 * never runs alongside exit.sh. */
enum { IDLE, GAME, GRACE, EXITING };
#define GRACE_MS 10000

static const char *script_dir, *flag_file = "/run/gameboost/running.flag";
static int sock = -1, sigfd = -1, pidfd = -1;
static pid_t current;
static int state = IDLE, need_scan, want_enter, want_resume, stopping;
static int track_lost; /* the tracked game was already gone */
static int64_t grace_until;

static struct {
  pid_t pid;
  int tries;
  int64_t due;
  int64_t deadline; /* rename watch: 0 = not started yet, -1 = over */
} pending[MAX_PENDING];
static int npending;
static unsigned long stat_events, stat_checks, stat_storms;
static int64_t storm_until, win_start;
static unsigned win_events;
static int overflowed, stormy;

static struct {
  pid_t tgid;
  int queued; /* a check for it is pending */
  int64_t deadline;
} watch[WATCH_MAX];
static int nwatch;
static unsigned long stat_renames;

/* Event types requested while listening (0 = not listening). A LISTEN on a
 * socket that already listens only replaces its filter, so switching between
 * EXEC and EXEC|COMM does not touch the kernel's listener count. */
static unsigned cur_mask;

static void listen_for(unsigned mask) {
  if (sock >= 0 && mask != cur_mask &&
      !cn_control(sock, PROC_CN_MCAST_LISTEN, mask))
    cur_mask = mask;
}

/* The watch list is kept: listening again re-checks it (resume_watch). */
static void stop_listening(void) {
  if (sock >= 0)
    cn_control(sock, PROC_CN_MCAST_IGNORE, 0);
  cur_mask = 0;
}

static int64_t now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

/* One journal line, with a syslog priority prefix journald parses on
 * stdout: info by default, warning for hook failures, deadline kills and
 * storms. */
static void vlog(int prio, const char *fmt, va_list ap) {
  char b[CMD_MAX + 128];
  int n = snprintf(b, sizeof b, "<%d>", prio);
  int m = vsnprintf(b + n, sizeof b - 1 - n, fmt, ap);
  if (m < 0)
    return;
  n += m;
  if (n > (int)sizeof b - 2)
    n = sizeof b - 2;
  b[n++] = '\n';
  for (char *p = b; p < b + n; ++p) /* show Windows paths with '/' */
    if (*p == '\\')
      *p = '/';
  (void)!write(1, b, (size_t)n);
}

static void logmsg(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logmsg(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vlog(6, fmt, ap);
  va_end(ap);
}

static void logwarn(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logwarn(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vlog(4, fmt, ap);
  va_end(ap);
}

/* ------------------------------------------------------------------------- */
/* Hooks                                                                     */
/* ------------------------------------------------------------------------- */

/* Every hook runs in a process group of its own, so a deadline or the end of
 * game mode reaches the background jobs it started too. Deadlines bound each
 * run; past one the group gets SIGTERM, HOOK_KILL_MS later SIGKILL. */
enum { H_START, H_ADAPT, H_EXIT, H_NOTIFY, H_STUCK };
static const char *const hook_name[] = {"start.sh", "adapt.sh", "exit.sh",
                                        "notify.sh", "hook"};
static const int hook_ms[] = {30000, 60000, 8000, 5000, 0};
#define HOOK_MAX 8
#define ADAPT_LOW 3 /* adapt.sh's status: too little memory to reclaim */
#define HOOK_KILL_MS 2000
#define STOP_WAIT_MS 500 /* start.sh: SIGTERM -> SIGKILL -> given up */

static struct {
  pid_t pid; /* also its process group */
  int kind, stage, quiet;
  int64_t started, deadline;
} hooks[HOOK_MAX];
static int nhooks;

/* Process groups of start.sh runs of this game mode: their background jobs
 * (freeze, reclaim, desktop trims) can outlive the run. adapt.sh starts
 * none: its leader is all there is to stop.
 * A leader that ended is left a zombie (seen with WNOWAIT) until the groups
 * are stopped, so its PID, the group's number, can't be reused by an
 * unrelated process group in the meantime. */
#define GROUPS_MAX 8
static pid_t start_groups[GROUPS_MAX];
static int ngroups, npinned;
static unsigned char pinned[GROUPS_MAX]; /* leader ended, not yet reaped */

static time_t mode_since;
static unsigned long long cur_appid;
static char cur_exe[EXE_MAX + 1];

/* Normal priority for a child: we run SCHED_IDLE / nice 19 / idle I/O, which
 * it would otherwise inherit and starve under game load. Raw syscalls only:
 * it also runs in the vfork child (see spawn). */
static void reset_priority(void) {
  struct sched_param sp = {0};
  sigset_t none;
  sigemptyset(&none);
  sigprocmask(SIG_SETMASK, &none, NULL);
  sched_setscheduler(0, SCHED_OTHER, &sp);
  setpriority(PRIO_PROCESS, 0, 0);
  syscall(SYS_ioprio_set, 1 /* WHO_PROCESS */, 0, (2 << 13) | 4 /* BE 4 */);
}

static void drop_group(int g) {
  if (pinned[g]) {
    waitpid(start_groups[g], NULL, WNOHANG);
    --npinned;
  }
  --ngroups;
  memmove(start_groups + g, start_groups + g + 1,
          (size_t)(ngroups - g) * sizeof *start_groups);
  memmove(pinned + g, pinned + g + 1, (size_t)(ngroups - g));
}

static int group_of(pid_t pid) {
  for (int g = 0; g < ngroups; ++g)
    if (start_groups[g] == pid)
      return g;
  return -1;
}

static int has_hook(int kind) {
  for (int i = 0; i < nhooks; ++i)
    if (hooks[i].kind == kind)
      return 1;
  return 0;
}

/* Runs that change settings during game mode: stopped before exit.sh. */
static int is_start_kind(int kind) { return kind == H_START || kind == H_ADAPT; }

static void signal_hook(pid_t pid, int sig) {
  if (kill(-pid, sig) && errno == ESRCH) /* not a group (yet): the leader */
    kill(pid, sig);
}

/* Start a hook of KIND. The vfork child shares our memory until execv, so
 * it makes only raw syscalls (setpgid, sigprocmask, sched_setscheduler,
 * setpriority, ioprio_set, execv) and touches no libc state: the same shape
 * as glibc's posix_spawn with POSIX_SPAWN_SETPGROUP. */
static pid_t spawn(int kind, char *const argv[]) {
  /* Room is kept for start.sh and exit.sh. */
  if (nhooks == HOOK_MAX || (kind == H_NOTIFY && nhooks >= HOOK_MAX - 2)) {
    logwarn("Too many hooks running: %s not started", hook_name[kind]);
    return -1;
  }
  pid_t pid = vfork();
  if (pid == 0) {
    setpgid(0, 0);
    reset_priority();
    execv(argv[0], argv);
    _exit(127);
  }
  if (pid < 0) {
    logwarn("Cannot start %s: %s", hook_name[kind], strerror(errno));
    return -1;
  }
  int64_t now = now_ms();
  hooks[nhooks].pid = pid;
  hooks[nhooks].kind = kind;
  hooks[nhooks].stage = 0;
  hooks[nhooks].quiet = 0;
  hooks[nhooks].started = now;
  hooks[nhooks].deadline = now + hook_ms[kind];
  ++nhooks;
  if (kind == H_START) {
    if (ngroups == GROUPS_MAX) /* oldest first: its jobs check the flag */
      drop_group(0);
    pinned[ngroups] = 0;
    start_groups[ngroups++] = pid;
  }
  return pid;
}

static pid_t run_script(int kind, const char *name, const char *arg) {
  char path[4096];
  snprintf(path, sizeof path, "%s/%s", script_dir, name);
  char *argv[] = {path, (char *)arg, NULL};
  return spawn(kind, argv);
}

static void notify(const char *msg) {
  if (!stopping)
    run_script(H_NOTIFY, "notify.sh", msg);
}

/* notify.sh MESSAGE APPID EXE: it names the game (Steam's name for APPID,
 * else EXE). */
static void notify_game(const char *msg) {
  char path[4096], id[24];
  if (stopping)
    return;
  snprintf(path, sizeof path, "%s/notify.sh", script_dir);
  snprintf(id, sizeof id, "%llu", cur_appid);
  char *argv[] = {path, (char *)msg, id, cur_exe, NULL};
  spawn(H_NOTIFY, argv);
}

/* start.sh PID... */
static void run_start(struct found *f) {
  char path[4096], pids[MAX_FOUND][12];
  char *argv[MAX_FOUND + 2];
  int argc = 0;
  snprintf(path, sizeof path, "%s/start.sh", script_dir);
  argv[argc++] = path;
  for (int i = 0; i < f->n; ++i) {
    snprintf(pids[i], sizeof pids[i], "%d", (int)f->pid[i]);
    argv[argc++] = pids[i];
  }
  argv[argc] = NULL;
  spawn(H_START, argv);
}

static void exit_done(void);
static void adapt_done(int st);

/* Log how a hook ended: only failures, and not the runs we stopped. */
static int on_reaped(pid_t pid, int st) {
  int i = 0;
  while (i < nhooks && hooks[i].pid != pid)
    ++i;
  if (i == nhooks)
    return 0; /* not a hook (inherited across exec) */

  double secs = (double)(now_ms() - hooks[i].started) / 1000;
  const char *name = hook_name[hooks[i].kind];
  int kind = hooks[i].kind;
  if (hooks[i].quiet)
    ;
  else if (kind == H_ADAPT && WIFEXITED(st) && WEXITSTATUS(st) == ADAPT_LOW)
    ; /* not a failure: too little to reclaim */
  else if (WIFEXITED(st) && WEXITSTATUS(st) == 127) {
    logwarn("%s exited 127 after %.1f s (exec failed or command not found)",
            name, secs);
    /* A broken installation, the one hook failure worth a notification
     * (the rest go to the journal only). */
    if (hooks[i].kind != H_NOTIFY && hooks[i].kind != H_STUCK) {
      char msg[64];
      snprintf(msg, sizeof msg, "GameBoost could not run %s", name);
      notify(msg);
    }
  }
  else if (WIFEXITED(st) && WEXITSTATUS(st))
    logwarn("%s exited %d after %.1f s", name, WEXITSTATUS(st), secs);
  else if (WIFSIGNALED(st))
    logwarn("%s killed by signal %d after %.1f s", name, WTERMSIG(st), secs);

  hooks[i] = hooks[--nhooks];
  if (kind == H_ADAPT)
    adapt_done(st);
  return kind == H_EXIT;
}

/* Reap the hooks that ended, each by PID: a start group's leader stays a
 * zombie (see start_groups). Other children (inherited across exec) are
 * reaped as a whole only while no zombie is pinned, which waitpid(-1) would
 * take too. */
static void reap(void) {
  int exited = 0;
  for (int i = 0; i < nhooks;) {
    pid_t pid = hooks[i].pid;
    int g = group_of(pid);
    siginfo_t si = {0};
    if (waitid(P_PID, (id_t)pid, &si, WEXITED | WNOHANG | (g >= 0 ? WNOWAIT : 0)) ||
        si.si_pid != pid) {
      ++i;
      continue;
    }
    if (g >= 0) {
      pinned[g] = 1;
      ++npinned;
    }
    int st = si.si_code == CLD_EXITED ? (si.si_status & 0xff) << 8
                                       : (si.si_status & 0x7f);
    exited |= on_reaped(pid, st); /* removes hooks[i] */
  }
  if (!npinned) {
    pid_t p;
    int st;
    while ((p = waitpid(-1, &st, WNOHANG)) > 0)
      ;
  }
  if (exited)
    exit_done();
}

static int64_t hook_deadline(void) {
  int64_t d = INT64_MAX;
  for (int i = 0; i < nhooks; ++i)
    if (hooks[i].deadline < d)
      d = hooks[i].deadline;
  return d;
}

static void check_hook_deadlines(void) {
  int64_t now = now_ms();
  for (int i = 0; i < nhooks; ++i) {
    if (hooks[i].deadline > now)
      continue;
    const char *name = hook_name[hooks[i].kind];
    switch (hooks[i].stage++) {
    case 0:
      logwarn("%s still running after %d s: stopping it", name,
              hook_ms[hooks[i].kind] / 1000);
      signal_hook(hooks[i].pid, SIGTERM);
      hooks[i].deadline = now + HOOK_KILL_MS;
      break;
    case 1:
      logwarn("%s ignored SIGTERM: killing it", name);
      signal_hook(hooks[i].pid, SIGKILL);
      hooks[i].deadline = now + HOOK_KILL_MS;
      break;
    default: /* stuck in the kernel: reaped whenever it ends */
      logwarn("%s does not end after SIGKILL: no longer waiting for it", name);
      hooks[i].deadline = INT64_MAX;
      int was_exit = hooks[i].kind == H_EXIT;
      hooks[i].kind = H_STUCK;
      if (was_exit)
        exit_done();
    }
  }
}

/* The end of game mode: stop every start.sh and adapt.sh group of it and
 * wait (bounded) for the runs to end, so exit.sh never runs alongside one. A trim killed
 * midway is restored all the same: its effects are recorded first. */
static void stop_start_groups(void) {
  for (int g = 0; g < ngroups; ++g)
    kill(-start_groups[g], SIGTERM);
  for (int i = 0; i < nhooks; ++i)
    if (hooks[i].kind == H_ADAPT)
      signal_hook(hooks[i].pid, SIGTERM);
  while (ngroups)
    drop_group(ngroups - 1); /* each leader reaped (or no longer pinned) */

  int sig = SIGTERM;
  int64_t until = now_ms() + STOP_WAIT_MS;
  for (;;) {
    int alive = 0;
    for (int i = 0; i < nhooks; ++i)
      if (is_start_kind(hooks[i].kind)) {
        hooks[i].quiet = 1;
        alive = 1;
      }
    if (!alive)
      return;
    reap();
    if (now_ms() < until) {
      nanosleep(&(struct timespec){0, 20 * 1000000}, NULL);
      continue;
    }
    if (sig == SIGKILL) { /* stuck in the kernel: reaped whenever it ends */
      for (int i = 0; i < nhooks; ++i)
        if (is_start_kind(hooks[i].kind)) {
          logwarn("%s does not end after SIGKILL: no longer waiting for it",
                  hook_name[hooks[i].kind]);
          hooks[i].kind = H_STUCK;
          hooks[i].deadline = INT64_MAX;
        }
      return;
    }
    sig = SIGKILL;
    for (int i = 0; i < nhooks; ++i)
      if (is_start_kind(hooks[i].kind))
        signal_hook(hooks[i].pid, SIGKILL);
    until = now_ms() + STOP_WAIT_MS;
  }
}

static int queue_check(pid_t pid, int64_t due, int64_t deadline) {
  if (npending == MAX_PENDING) {
    overflowed = 1; /* storm mode takes over */
    return 0;
  }
  pending[npending].pid = pid;
  pending[npending].tries = 0;
  pending[npending].due = due;
  pending[npending].deadline = deadline;
  ++npending;
  return 1;
}

/* A process that execs again right away (Nix wrapper -> wrapped program,
 * env -> interpreter) would be checked twice at the same moment: skip it
 * when it repeats the last queued check. No search further back, which would
 * cost more per event under exec bursts than the checks it saves. */
static void add_pending(pid_t pid, int64_t due) {
  ++stat_events;
  ++win_events;
  if (npending && pending[npending - 1].pid == pid &&
      pending[npending - 1].due == due && !pending[npending - 1].deadline)
    return;
  queue_check(pid, due, 0);
}

static int watched(pid_t tgid) {
  for (int i = 0; i < nwatch; ++i)
    if (watch[i].tgid == tgid)
      return i;
  return -1;
}

static void unwatch(int i) {
  watch[i] = watch[--nwatch];
  if (!nwatch && cur_mask) /* not while unsubscribed (storm, play) */
    listen_for(PROC_EVENT_EXEC);
}

/* Returns 1 if TGID is newly watched (COMM events are on from here). A full
 * list makes room: the entry closest to its deadline gets its last check. */
static int watch_add(pid_t tgid, int64_t deadline) {
  static int64_t full_logged;
  if (watched(tgid) >= 0)
    return 0;
  if (nwatch == WATCH_MAX) {
    int e = 0;
    for (int i = 1; i < nwatch; ++i)
      if (watch[i].deadline < watch[e].deadline)
        e = i;
    queue_check(watch[e].tgid, 0, -1);
    watch[e] = watch[--nwatch];
    int64_t now = now_ms();
    if (now - full_logged >= 60000) {
      full_logged = now;
      logmsg("Many Wine processes starting: watching the %d newest",
             WATCH_MAX);
    }
  }
  watch[nwatch].tgid = tgid;
  watch[nwatch].queued = 0;
  watch[nwatch].deadline = deadline;
  ++nwatch;
  if (cur_mask)
    listen_for(PROC_EVENT_EXEC | PROC_EVENT_COMM);
  return 1;
}

/* Listening again (after a storm or a game): each watched process may have
 * been renamed meanwhile, so it is checked now; one past its deadline gets
 * its last check and leaves the list. Renames are requested again while
 * any remain. Never during play. */
static void resume_watch(void) {
  int64_t now = now_ms();
  for (int i = 0; i < nwatch;) {
    int over = watch[i].deadline <= now;
    watch[i].queued = queue_check(watch[i].tgid, 0, over ? -1 : watch[i].deadline) && !over;
    if (over)
      watch[i] = watch[--nwatch];
    else
      ++i;
  }
  listen_for(nwatch ? PROC_EVENT_EXEC | PROC_EVENT_COMM : PROC_EVENT_EXEC);
}

/* A thread of TGID was renamed. Wine's preloader first names the process
 * "wine"/"wine64" before its own argv is rewritten, so that one is skipped;
 * the next rename comes after the final cmdline is in place. */
static void on_rename(pid_t tgid, const char *comm) {
  ++stat_renames;
  int i = watched(tgid);
  if (i < 0 || watch[i].queued || !strncmp(comm, "wine", 4))
    return;
  /* one check per batch of renames; none queued if the queue is full */
  watch[i].queued = queue_check(tgid, 0, watch[i].deadline);
}

/* Renames are coming in faster than the socket queue can hold (thread
 * naming bursts). Lost renames are not an exec storm: stop watching renames,
 * re-check each watched process later (it is watched again then if its
 * deadline has not passed), and let a full scan catch any exec events lost
 * with them. */
static int64_t renames_off_until; /* no new watches before (seed_watch) */

static void give_up_renames(int64_t now) {
  static int64_t last_log = INT64_MIN / 2;
  for (int i = 0; i < nwatch; ++i)
    queue_check(watch[i].tgid, now + WATCH_FULL_RETRY_MS, watch[i].deadline);
  nwatch = 0;
  listen_for(PROC_EVENT_EXEC);
  need_scan = 1;
  renames_off_until = now + WATCH_FULL_RETRY_MS;
  if (now - last_log >= 60000) {
    last_log = now;
    logmsg("Too many thread renames: re-checking Wine processes in %d s",
           WATCH_FULL_RETRY_MS / 1000);
  }
}

/* Drop watched processes that are gone or past their deadline (with one
 * last check for the latter). */
static void expire_watch(int64_t now) {
  for (int i = 0; i < nwatch;) {
    if (kill(watch[i].tgid, 0) && errno == ESRCH) {
      unwatch(i);
    } else if (watch[i].deadline <= now) {
      queue_check(watch[i].tgid, 0, -1);
      unwatch(i);
    } else {
      ++i;
    }
  }
}

/* Read every queued event, up to EV_BATCH datagrams per syscall (netlink
 * delivers one datagram per exec, so plain recv() costs a syscall each). */
#define EV_BATCH 64
#define EV_SIZE 256 /* one proc-connector datagram is ~80 bytes */

static int drain_events(void) {
  static char bufs[EV_BATCH][EV_SIZE] __attribute__((aligned(8)));
  static struct iovec iov[EV_BATCH];
  static struct mmsghdr msgs[EV_BATCH];
  int64_t due = now_ms() + FIRST_CHECK_MS;
  unsigned long before = stat_events;

  for (;;) {
    for (int i = 0; i < EV_BATCH; ++i) {
      iov[i].iov_base = bufs[i];
      iov[i].iov_len = EV_SIZE;
      msgs[i].msg_hdr = (struct msghdr){.msg_iov = &iov[i], .msg_iovlen = 1};
    }

    int got = recvmmsg(sock, msgs, EV_BATCH, MSG_DONTWAIT, NULL);
    if (got < 0) {
      if (errno == EINTR)
        continue;
      if (errno == ENOBUFS) { /* events lost */
        if (cur_mask & PROC_EVENT_COMM)
          give_up_renames(now_ms());
        else
          overflowed = 1; /* storm mode takes over */
        need_scan = 1;
        continue;
      }
      return (int)(stat_events - before); /* EAGAIN: drained */
    }

    for (int m = 0; m < got; ++m) {
      size_t n = msgs[m].msg_len;
      for (struct nlmsghdr *nl = (void *)bufs[m]; NLMSG_OK(nl, n);
           nl = NLMSG_NEXT(nl, n)) {
        struct cn_msg *cn = NLMSG_DATA(nl);
        struct proc_event *ev = (void *)cn->data;
        if (ev->what == PROC_EVENT_EXEC)
          add_pending(ev->event_data.exec.process_tgid, due);
        else if (ev->what == PROC_EVENT_COMM)
          on_rename(ev->event_data.comm.process_tgid,
                    ev->event_data.comm.comm);
      }
    }

    if (got < EV_BATCH) /* queue empty: skip the final EAGAIN round trip */
      return (int)(stat_events - before);
  }
}

/* Check processes whose first/next check is due. Returns 1 if a game was
 * found (a full scan then collects all game PIDs for start.sh). */
static int check_pending(void) {
  static char buf[CMD_MAX];
  int64_t now = now_ms();
  int hit = 0;

  for (int i = 0; i < npending;) {
    if (pending[i].due > now) {
      ++i;
      continue;
    }
    ++stat_checks;
    char *cmd;
    /* kill(pid, 0) is far cheaper than a failed /proc path lookup, and most
     * programs started at high rates (compilers, scripts) are gone by now. */
    ssize_t n = kill(pending[i].pid, 0) && errno == ESRCH
                    ? -1
                    : read_cmdline(pending[i].pid, buf, &cmd);
    int keep = 0, w = watched(pending[i].pid);
    if (w >= 0)
      watch[w].queued = 0;
    if (n > 0 && is_game(cmd, (size_t)n)) {
      if (!ignored_app(pending[i].pid, cmd, (size_t)n))
        hit = 1;
      else if (w >= 0)
        unwatch(w); /* an ignored app: its renames don't matter */
    } else if (n > 0 && marker_hit(pending[i].pid, cmd, (size_t)n)) {
      hit = 1;
    } else if (n > 0 && has_lit(cmd, (size_t)n, &wine_lit) &&
               !set_matches(&excls, cmd, (size_t)n)) {
      int64_t deadline =
          pending[i].deadline ? pending[i].deadline : now + WATCH_MS;
      if (w >= 0) {
        /* still watched: the next rename brings the next check */
      } else if (deadline <= now) {
        /* its watch is over: this was the last check */
      } else if (watch_add(pending[i].pid, deadline)) {
        /* It may have been renamed just before COMM events were on. */
        n = read_cmdline(pending[i].pid, buf, &cmd);
        hit |= n > 0 && is_game(cmd, (size_t)n) &&
               !ignored_app(pending[i].pid, cmd, (size_t)n);
      } else if (watched(pending[i].pid) < 0 && !pending[i].tries) {
        pending[i].due = now + WATCH_FULL_RETRY_MS; /* list full */
        pending[i].deadline = deadline;
        pending[i].tries = 1;
        keep = 1;
      }
    } else if (w >= 0) {
      unwatch(w); /* gone, or no longer a Wine command line */
    }
    if (keep)
      ++i;
    else
      pending[i] = pending[--npending];
  }
  return hit;
}

/* Age of PID in ms (its start time against CLOCK_BOOTTIME), or -1. */
static int64_t proc_age_ms(pid_t pid) {
  static long tck;
  char buf[512];
  if (!tck)
    tck = sysconf(_SC_CLK_TCK);
  if (read_proc(pid, "stat", buf, sizeof buf) <= 0)
    return -1;
  char *p = strrchr(buf, ')');
  if (!p)
    return -1;
  for (int f = 2; f < 22 && p; ++f) /* field 22: starttime */
    p = strchr(p + 1, ' ');
  if (!p)
    return -1;
  unsigned long long st = strtoull(p + 1, NULL, 10);
  struct timespec t;
  clock_gettime(CLOCK_BOOTTIME, &t);
  int64_t now = (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
  return now - (int64_t)(st * 1000 / (unsigned long long)tck);
}

/* full_scan: a young Wine process not yet renamed to its .exe (its exec
 * event came while we weren't listening, or before the daemon started) is
 * watched for the rename like one seen through its exec event. */
static void seed_watch(pid_t pid, const char *cmd, size_t n) {
  if (!cur_mask || state == GAME || !has_lit(cmd, n, &wine_lit) ||
      set_matches(&excls, cmd, n) || watched(pid) >= 0)
    return;
  int64_t age = proc_age_ms(pid), now = now_ms();
  if (age < 0 || age >= WATCH_MS)
    return;
  if (now < renames_off_until) /* renames given up: checked again later */
    queue_check(pid, renames_off_until, now + (WATCH_MS - age));
  else
    watch_add(pid, now + (WATCH_MS - age));
}

static int64_t next_due(void) {
  int64_t d = INT64_MAX;
  for (int i = 0; i < npending; ++i)
    if (pending[i].due < d)
      d = pending[i].due;
  return d;
}

/* ------------------------------------------------------------------------- */
/* During play                                                               */
/* ------------------------------------------------------------------------- */

/* Exec events stay on during play (without renames): a process the game
 * starts later, or one started by a process the boost missed (Steam's
 * pressure-vessel, Proton's python, a launcher), is boosted here as soon as
 * its first check is due, with no /proc walk in bash. A process belongs to
 * the game if it is a game itself or descends from one of its root
 * processes; sharing a cgroup never counts (that would boost Steam). Changes
 * that need records (cgroup weights) and everything else during the game go
 * through adapt.sh, one run at a time. */

/* adapt.sh verbs, as bits; cgroup boosts go as "cg:PID" arguments. */
enum {
  V_RENDER = 1,
  V_PAGEOUT = 2,
  V_TREE = 4,
  V_DEMOTE = 8,
  V_RECLAIM = 16,
  V_RESUME = 32,
  V_AC = 64,
  V_SCOPE = 128,
};
static const char *const verb_names[] = {"render",  "pageout", "tree",
                                         "demote",  "reclaim", "resume",
                                         "ac",      "scope"};
#define NVERBS (int)(sizeof verb_names / sizeof *verb_names)

static unsigned adapt_pending, adapt_running;
#define CG_PIDS_MAX 16
static pid_t cg_pids[CG_PIDS_MAX];
static int ncg_pids;

/* Follow-ups, counted from entering game mode (or another game taking
 * over): the render thread is picked once loading is likely over, and again
 * later in case a long load decided it; Steam's helper is paged out once the
 * overlay is set up. Game processes started meanwhile next to the game (in
 * its launcher's cgroup) join the game's scope at the same times. */
static const struct {
  int ms;
  unsigned verb;
} followups[] = {
    {30000, V_RENDER | V_SCOPE},
    {90000, V_PAGEOUT},
    {150000, V_RENDER | V_SCOPE},
    {600000, V_RENDER | V_SCOPE}};
#define NFOLLOWUPS (int)(sizeof followups / sizeof *followups)
static int64_t fu_base;
static int fu_next = NFOLLOWUPS;

static struct found roots; /* the game's root processes */
static int64_t ac_due;     /* AC changed: act once it settles (0 = no) */
#define AC_SETTLE_MS 2000
static unsigned long stat_boosts;
/* Boosts logged per game mode; the rest are only counted (shader compilers
 * and helpers can start hundreds). */
#define BOOST_LOG_MAX 16
static unsigned play_boosts;

/* Memory pressure trigger: the game stalled on memory for 150 ms within
 * 2 s. Then adapt.sh reclaims from other apps, at most every 30 s; after
 * ADAPT_LOW_MAX runs in a row with too little to reclaim, the trigger is
 * dropped for the rest of the game. */
static int psifd = -1;
static int64_t last_reclaim;
static int low_reclaims;
#define RECLAIM_EVERY_MS 30000
#define ADAPT_LOW_MAX 3

/* cgroups seen during play: the game's (their weight is raised once) and
 * others already looked at for demotion. */
#define CG_SEEN_MAX 64
#define CG_PATH_MAX 512
static char cg_seen[CG_SEEN_MAX][CG_PATH_MAX];
static int ncg_seen;

/* Read a small /proc/PID/NAME file into BUF (NUL-terminated). */
static ssize_t read_proc(pid_t pid, const char *name, char *buf, size_t n) {
  char path[64];
  snprintf(path, sizeof path, "%d/%s", (int)pid, name);
  int fd = openat(procfd, path, O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return -1;
  ssize_t r;
  do
    r = read(fd, buf, n - 1);
  while (r < 0 && errno == EINTR);
  close(fd);
  if (r < 0)
    return -1;
  buf[r] = '\0';
  return r;
}

/* CG = PID's cgroup v2 path ("0::PATH"). */
static int cgroup_of(pid_t pid, char *cg, size_t n) {
  char buf[CG_PATH_MAX + 64];
  ssize_t r = read_proc(pid, "cgroup", buf, sizeof buf);
  if (r <= 0)
    return -1;
  for (char *l = buf; l && *l; l = strchr(l, '\n'), l = l ? l + 1 : NULL)
    if (!strncmp(l, "0::", 3)) {
      size_t len = strcspn(l + 3, "\n");
      if (len >= n)
        return -1;
      memcpy(cg, l + 3, len);
      cg[len] = '\0';
      return 0;
    }
  return -1;
}

/* Returns 1 if CG was not seen before (and is now). */
static int cg_seen_add(const char *cg) {
  for (int i = 0; i < ncg_seen; ++i)
    if (!strcmp(cg_seen[i], cg))
      return 0;
  if (ncg_seen == CG_SEEN_MAX)
    return 0; /* full: no more cgroup changes this game */
  snprintf(cg_seen[ncg_seen++], CG_PATH_MAX, "%s", cg);
  return 1;
}

/* start.sh demotes these apps' cgroups for the game (deprioritize_
 * background); one started during the game is demoted by adapt.sh. */
static int is_demote_cg(const char *cg) {
  const char *app = strstr(cg, "/app.slice/app-");
  return app && !strchr(app + 11, '/') &&
         (strcasestr(app, "thunderbird") || strcasestr(app, "qbittorrent"));
}

/* The parent of PID, from /proc/PID/stat ("PID (COMM) STATE PPID ..."; COMM
 * may contain anything, so parse after the last ") "). */
static pid_t ppid_of(pid_t pid) {
  char buf[512];
  if (read_proc(pid, "stat", buf, sizeof buf) <= 0)
    return 0;
  char *p = strrchr(buf, ')');
  if (!p || p[1] != ' ' || !p[2] || p[3] != ' ')
    return 0;
  return (pid_t)strtol(p + 4, NULL, 10);
}

static int in_roots(pid_t pid) {
  for (int i = 0; i < roots.n; ++i)
    if (roots.pid[i] == pid)
      return 1;
  return 0;
}

/* 2: a game process itself; 1: a descendant of a root process; 0: not the
 * game's. Steam's reaper is a child subreaper, so Proton's processes stay
 * below it even when their parents exit. */
#define ANCESTRY_MAX 64
static int game_member(pid_t pid, const char *cmd, ssize_t n) {
  if (n > 0 && is_game(cmd, (size_t)n) && !ignored_app(pid, cmd, (size_t)n))
    return 2;
  pid_t p = pid;
  for (int hops = 0; hops < ANCESTRY_MAX; ++hops) {
    p = ppid_of(p);
    if (p <= 1)
      break;
    if (in_roots(p))
      return 1;
  }
  /* Another game known by its launcher's marker. */
  return n > 0 && marker_hit(pid, cmd, (size_t)n) ? 2 : 0;
}

/* A Wine process that sets its own thread priorities: argv0 is a Windows
 * path or a Wine binary, and RLIMIT_NICE lets wineserver map Windows
 * priorities to nice values (start.sh's wine_sets_nice). Such a process gets
 * the I/O boost only. */
static int wine_sets_nice(pid_t pid) {
  char buf[512];
  if (read_proc(pid, "cmdline", buf, sizeof buf) <= 0)
    return 0;
  const char *a0 = buf, *base = strrchr(a0, '/');
  base = base ? base + 1 : a0;
  size_t bl = strlen(base);
  int wine = (((a0[0] | 32) >= 'a' && (a0[0] | 32) <= 'z') && a0[1] == ':' &&
              (a0[2] == '\\' || a0[2] == '/')) ||
             !strcmp(base, "wine") || !strcmp(base, "wine64") ||
             (bl >= 14 && !strcmp(base + bl - 14, "wine-preloader")) ||
             (bl >= 16 && !strcmp(base + bl - 16, "wine64-preloader"));
  if (!wine)
    return 0;
  struct rlimit rl;
  if (prlimit(pid, RLIMIT_NICE, NULL, &rl))
    return 0;
  return rl.rlim_cur == RLIM_INFINITY || rl.rlim_cur > 20;
}

/* oom_score_adj lowered by 99 from an inherited default (0, 100, 200), as
 * start.sh's oom_protect. */
static void oom_protect(pid_t pid) {
  char path[40], buf[16];
  snprintf(path, sizeof path, "%d/oom_score_adj", (int)pid);
  int fd = openat(procfd, path, O_RDWR | O_CLOEXEC);
  if (fd < 0)
    return;
  ssize_t n = read(fd, buf, sizeof buf - 1);
  if (n > 0) {
    buf[n] = 0;
    buf[strcspn(buf, "\n")] = 0;
    const char *to = !strcmp(buf, "0")     ? "-99"
                     : !strcmp(buf, "100") ? "1"
                     : !strcmp(buf, "200") ? "101"
                                           : NULL;
    if (to)
      (void)!pwrite(fd, to, strlen(to), 0);
  }
  close(fd);
}

/* Nice -11 for every thread (nice is per thread), unless one is already
 * higher; I/O best effort, level 0; OOM bias. As start.sh's
 * set_process_priority. */
static void boost_process(pid_t pid, int io_only) {
  char path[32];
  oom_protect(pid);
  snprintf(path, sizeof path, "%d/task", (int)pid);
  int fd = openat(procfd, path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (fd < 0)
    return;
  static char dirbuf[4096];
  long nread;
  while ((nread = syscall(SYS_getdents64, fd, dirbuf, sizeof dirbuf)) > 0)
    for (long pos = 0; pos < nread;) {
      struct {
        uint64_t ino;
        int64_t off;
        unsigned short reclen;
        unsigned char type;
        char name[];
      } *e = (void *)(dirbuf + pos);
      pos += e->reclen;
      if (e->name[0] < '1' || e->name[0] > '9')
        continue;
      id_t tid = (id_t)strtol(e->name, NULL, 10);
      if (!io_only) {
        errno = 0;
        int prio = getpriority(PRIO_PROCESS, tid);
        if (!errno && prio > -11)
          setpriority(PRIO_PROCESS, tid, -11);
      }
      syscall(SYS_ioprio_set, 1 /* WHO_PROCESS */, (int)tid,
              (2 << 13) | 0 /* BE 0 */);
    }
  close(fd);
}

/* A process exec'd during play, now due for its check. */
static void on_play_exec(pid_t pid) {
  static char buf[CMD_MAX];
  char comm[32], cg[CG_PATH_MAX];
  char *cmd;

  if (read_proc(pid, "comm", comm, sizeof comm) <= 0)
    return;
  comm[strcspn(comm, "\n")] = '\0';
  /* wineserver sets its own priority; Steam's web helper is Steam's. */
  if (!strcmp(comm, "wineserver") || !strcmp(comm, "steamwebhelper"))
    return;
  ssize_t n = read_cmdline(pid, buf, &cmd);
  if (n <= 0)
    return;
  int member = game_member(pid, cmd, n);
  int have_cg = !cgroup_of(pid, cg, sizeof cg);

  if (!member) {
    if (have_cg && is_demote_cg(cg) && cg_seen_add(cg))
      adapt_pending |= V_DEMOTE;
    return;
  }
  if (member == 2 && !in_roots(pid) && roots.n < MAX_FOUND)
    roots.pid[roots.n++] = pid;
  boost_process(pid, wine_sets_nice(pid));
  ++stat_boosts;
  if (have_cg && cg_seen_add(cg) && ncg_pids < CG_PIDS_MAX)
    cg_pids[ncg_pids++] = pid;
  if (++play_boosts <= BOOST_LOG_MAX)
    logmsg("Boosted %s: PID=%d, comm=%s%s",
           member == 2 ? "another game process" : "a new game process",
           (int)pid, comm,
           play_boosts == BOOST_LOG_MAX ? " (further boosts not logged)" : "");
}

/* In exec order: a new game process joins the roots before its children,
 * exec'd in the same batch, are checked against them. */
static void check_pending_play(void) {
  static pid_t due[MAX_PENDING];
  int64_t now = now_ms();
  int ndue = 0, keep = 0;
  for (int i = 0; i < npending; ++i)
    if (pending[i].due > now)
      pending[keep++] = pending[i];
    else
      due[ndue++] = pending[i].pid;
  npending = keep;
  for (int i = 0; i < ndue; ++i) {
    ++stat_checks;
    if (kill(due[i], 0) && errno == ESRCH)
      continue;
    on_play_exec(due[i]);
  }
}

static void open_pressure(void) {
  if (psifd >= 0)
    return;
  int fd = open("/proc/pressure/memory", O_RDWR | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0)
    return; /* no PSI: no trigger */
  static const char trig[] = "some 150000 2000000";
  if (write(fd, trig, sizeof trig) < 0) {
    close(fd);
    return;
  }
  psifd = fd;
  low_reclaims = 0;
  last_reclaim = INT64_MIN / 2;
}

static void close_pressure(void) {
  if (psifd >= 0)
    close(psifd), psifd = -1;
}

static void on_pressure(void) {
  int64_t now = now_ms();
  if (now - last_reclaim < RECLAIM_EVERY_MS)
    return;
  last_reclaim = now;
  adapt_pending |= V_RECLAIM;
  logmsg("The game stalls on memory: reclaiming from other apps");
}

static int64_t followup_due(void) {
  return state == GAME && fu_next < NFOLLOWUPS
             ? fu_base + followups[fu_next].ms
             : INT64_MAX;
}

static void run_followups(void) {
  int64_t now = now_ms();
  while (state == GAME && fu_next < NFOLLOWUPS &&
         fu_base + followups[fu_next].ms <= now)
    adapt_pending |= followups[fu_next++].verb;
}

/* adapt.sh VERB... cg:PID... -- ROOT...: only in GAME, one at a time, and
 * never alongside start.sh or exit.sh; what comes up meanwhile waits. */
static int adapt_ready(void) {
  return state == GAME && (adapt_pending || ncg_pids) && !has_hook(H_ADAPT) &&
         !has_hook(H_START) && !has_hook(H_EXIT);
}

static void maybe_adapt(void) {
  if (!adapt_ready())
    return;

  static char path[4096], cgs[CG_PIDS_MAX][16], rp[MAX_FOUND][12];
  static char *argv[2 + NVERBS + CG_PIDS_MAX + 1 + MAX_FOUND + 1];
  int argc = 0;
  snprintf(path, sizeof path, "%s/adapt.sh", script_dir);
  argv[argc++] = path;
  for (int v = 0; v < NVERBS; ++v)
    if (adapt_pending & (1u << v))
      argv[argc++] = (char *)verb_names[v];
  for (int i = 0; i < ncg_pids; ++i) {
    snprintf(cgs[i], sizeof cgs[i], "cg:%d", (int)cg_pids[i]);
    argv[argc++] = cgs[i];
  }
  argv[argc++] = "--";
  for (int i = 0; i < roots.n; ++i) {
    snprintf(rp[i], sizeof rp[i], "%d", (int)roots.pid[i]);
    argv[argc++] = rp[i];
  }
  argv[argc] = NULL;

  adapt_running = adapt_pending;
  adapt_pending = 0;
  ncg_pids = 0;
  spawn(H_ADAPT, argv);
}

/* adapt.sh ended with status ST. */
static void adapt_done(int st) {
  if (!(adapt_running & V_RECLAIM))
    return;
  if (WIFEXITED(st) && WEXITSTATUS(st) == ADAPT_LOW) {
    if (++low_reclaims >= ADAPT_LOW_MAX && psifd >= 0) {
      logmsg("Too little memory to reclaim: memory pressure trigger off for "
             "this game");
      close_pressure();
    }
  } else {
    low_reclaims = 0;
  }
}

/* Exec events during play: the same batching and storm handling as when
 * idle; a storm's end catches up with one tree boost instead of a scan. */
static int storm_check(int64_t now, int batch);

static void follow_events(void) {
  int64_t now = now_ms();
  if (storm_until) {
    if (now < storm_until)
      return;
    storm_until = 0;
    win_start = now;
    win_events = 0;
    listen_for(PROC_EVENT_EXEC);
    adapt_pending |= V_TREE;
    return;
  }
  int batch = drain_events();
  need_scan = 0; /* lost events: covered by the storm's catch-up */
  if (storm_check(now, batch))
    return;
  check_pending_play();
}

/* ------------------------------------------------------------------------- */
/* Game mode                                                                 */
/* ------------------------------------------------------------------------- */

static void track(pid_t pid) {
  if (pidfd >= 0)
    close(pidfd);
  current = pid;
  pidfd = (int)syscall(SYS_pidfd_open, pid, 0); /* -1 -> kill(0) polling */
  if (pidfd < 0 && errno == ESRCH)
    track_lost = 1; /* already gone: re-check right away */
}

/* The flag file marks game mode (auto-upgrade and the maintenance gate only
 * test that it exists) and holds what gameboost-status shows:
 *   pid=  since=  appid=  exe=  cmd=
 * (keys are only ever added: readers skip the ones they don't know)
 * Written to a temporary file and renamed, so it never appears half-written
 * or missing while game mode lasts. The daemon creates it; exit.sh removes
 * it once the restore that matters is done (the daemon again as a backstop
 * after exit.sh, and at startup). */
static void write_flag(struct found *f) {
  char tmp[4096];
  cur_appid = f->appid;
  snprintf(cur_exe, sizeof cur_exe, "%s", f->exe);

  snprintf(tmp, sizeof tmp, "%s.tmp", flag_file);
  int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
  if (fd >= 0) {
    dprintf(fd, "pid=%d\nsince=%lld\nappid=%llu\nexe=%s\ncmd=%s\n",
            (int)f->pid[0], (long long)mode_since, cur_appid, cur_exe,
            f->first_cmd);
    close(fd);
    if (!rename(tmp, flag_file))
      return;
    unlink(tmp);
  }
  /* Fallback: at least mark game mode. */
  fd = open(flag_file, O_WRONLY | O_CREAT | O_CLOEXEC, 0644);
  if (fd >= 0)
    close(fd);
}

/* Track F's first process; exec events stay on (no renames) for the
 * processes the game starts later. A new game mode starts over; a rebase
 * (another game took over) keeps the cgroups already boosted and boosts the
 * new processes' tree. */
static void play(struct found *f, int rebase) {
  state = GAME;
  npending = 0;
  nwatch = 0;
  if (!storm_until)
    listen_for(PROC_EVENT_EXEC);
  if (!rebase)
    play_boosts = 0;
  roots.n = f->n;
  memcpy(roots.pid, f->pid, (size_t)f->n * sizeof *f->pid);
  if (!rebase)
    ncg_seen = 0;
  char cg[CG_PATH_MAX];
  for (int i = 0; i < f->n; ++i) /* start.sh boosts these */
    if (!cgroup_of(f->pid[i], cg, sizeof cg))
      cg_seen_add(cg);
  if (rebase)
    adapt_pending |= V_TREE;
  fu_base = now_ms();
  fu_next = 0;
  open_pressure();
  track(f->pid[0]);
}

static void enter_game_mode(struct found *f) {
  mode_since = time(NULL);
  write_flag(f);
  logmsg("Detected game process: PID=%d, CMD='%s' session=%lld appid=%llu "
         "exe=%s",
         (int)f->pid[0], f->first_cmd, (long long)mode_since, cur_appid,
         cur_exe);
  run_start(f);
  notify_game("Switching to performance mode");
  play(f, 0);
}

/* Another game, or the same one again within the grace window: game mode
 * goes on. The per-process boost is applied to the new processes (adapt.sh
 * tree); nothing is restored, and nobody is notified. */
static void resume_game(struct found *f, const char *what) {
  write_flag(f);
  logmsg("%s: PID=%d, CMD='%s' session=%lld appid=%llu exe=%s", what,
         (int)f->pid[0], f->first_cmd, (long long)mode_since, cur_appid,
         cur_exe);
  play(f, 1);
}

static void leave_game_mode(void) {
  logmsg("Leaving game mode: session=%lld appid=%llu", (long long)mode_since,
         cur_appid);
  if (pidfd >= 0)
    close(pidfd), pidfd = -1;
  current = 0;
  adapt_pending = 0;
  ncg_pids = 0;
  fu_next = NFOLLOWUPS;
  ac_due = 0;
  close_pressure();
  stop_start_groups();
  state = EXITING;
  want_enter = 0;
  if (run_script(H_EXIT, "exit.sh", NULL) < 0)
    exit_done();
  notify("Switching to power-saving mode");
}

/* exit.sh ended (or was given up on). */
static void exit_done(void) {
  unlink(flag_file); /* backstop: exit.sh removes it itself */
  state = IDLE;
  if (!stopping)
    logmsg("Back in normal mode");
  if (want_enter) { /* a game was seen meanwhile: look again now */
    want_enter = 0;
    need_scan = 1;
  }
}

/* Settings restored by an earlier run that ended without restoring them
 * (killed, or its stop timed out): any of exit.sh's records. */
static int records_left(void) {
  static const char *const names[] = {"state", "cups", "frozen", "desktop",
                                      "units"};
  char path[4096];
  const char *slash = strrchr(flag_file, '/');
  int dirn = slash ? (int)(slash - flag_file) : 0;
  struct stat st;
  for (size_t i = 0; i < sizeof names / sizeof *names; ++i) {
    snprintf(path, sizeof path, "%.*s/%s", dirn, flag_file, names[i]);
    if (!stat(path, &st) && (i || st.st_size > 0))
      return 1;
  }
  return 0;
}

/* The kernel counts proc-connector listeners per LISTEN/IGNORE message and
 * does not decrement the count when a listening socket is closed, so exiting
 * while subscribed would leave every later fork/exec/exit (system-wide, until
 * reboot) building an event for nobody. Idempotent: IGNORE is only counted
 * if this socket is currently listening. */
static void unsubscribe(void) {
  if (sock >= 0)
    cn_control(sock, PROC_CN_MCAST_IGNORE, 0);
}

static void scan_and_maybe_enter(void) {
  static struct found f;
  need_scan = 0;
  full_scan(&f, 0);
  if (!f.n)
    return;
  if (state == EXITING) { /* entered once exit.sh is done */
    want_enter = 1;
    return;
  }
  if (state == GRACE)
    resume_game(&f, "Game back within the grace period");
  else
    enter_game_mode(&f);
}

/* The tracked game exited (or vanished): follow another game, or keep game
 * mode for GRACE_MS in case one comes back. */
static void on_game_exit(void) {
  static struct found f;

  logmsg("Game process ended: PID=%d", (int)current);
  if (pidfd >= 0)
    close(pidfd), pidfd = -1;
  track_lost = 0;

  /* Listen before scanning so nothing exec'd in between is missed. */
  state = GRACE;
  if (sock >= 0 && !storm_until) {
    resume_watch();
    (void)drain_events();
  }

  need_scan = 0;
  full_scan(&f, 0);
  if (f.n) {
    resume_game(&f, "Switched tracking to another game");
    return;
  }
  grace_until = now_ms() + GRACE_MS;
  logmsg("No game running: game mode ends in %d s unless one starts",
         GRACE_MS / 1000);
}

static void grace_over(void) {
  static struct found f;
  /* A last look: covers polling mode and a check that is not due yet. */
  need_scan = 0;
  full_scan(&f, 0);
  if (f.n)
    resume_game(&f, "Game back within the grace period");
  else
    leave_game_mode();
}

/* Signals arrive through the signalfd; several of a kind coalesce. */
static int got_child;

static void drain_signals(void) {
  struct signalfd_siginfo si;
  while (read(sigfd, &si, sizeof si) == sizeof si)
    switch (si.ssi_signo) {
    case SIGCHLD:
      got_child = 1;
      break;
    case SIGUSR1: /* gameboost-resume.service: back from suspend */
      want_resume = 1;
      break;
    case SIGUSR2: /* gameboost-ac.service: AC plugged in or pulled */
      ac_due = now_ms() + AC_SETTLE_MS;
      break;
    case SIGTERM:
    case SIGINT:
      stopping = 1;
      break;
    case SIGHUP:
      logmsg("SIGHUP ignored: reloading is not supported, restart the unit");
      break;
    default:
      logmsg("Signal %u ignored", si.ssi_signo);
    }
}

/* Leave game mode if needed, and wait for exit.sh within its deadline
 * (TimeoutStopSec leaves room for the kill escalation). */
static int shutdown_daemon(void) {
  /* Normal priority while stopping: the steps below are bounded by
   * TimeoutStopSec=, and SCHED_IDLE can wake up late under game load. */
  sched_setscheduler(0, SCHED_OTHER, &(struct sched_param){0});
  setpriority(PRIO_PROCESS, 0, 0);
  logmsg("Stopping: %lu exec events, %lu renames, %lu checks, "
         "%lu full scans, %lu storm periods, %lu processes boosted in play",
         stat_events, stat_renames, stat_checks, stat_scans, stat_storms,
         stat_boosts);
  if (state == GAME || state == GRACE)
    leave_game_mode();
  for (int i = 0; i < nhooks; ++i)
    if (hooks[i].kind == H_NOTIFY)
      signal_hook(hooks[i].pid, SIGKILL);

  while (has_hook(H_EXIT)) {
    int64_t d = hook_deadline() - now_ms();
    struct pollfd p = {sigfd, POLLIN, 0};
    if (poll(&p, 1, d < 0 ? 0 : d > 60000 ? 60000 : (int)d) < 0 &&
        errno != EINTR)
      break;
    drain_signals();
    reap();
    check_hook_deadlines();
  }
  unsubscribe();
  return 0;
}

/* ------------------------------------------------------------------------- */

/* After a batch of BATCH events: start a storm period if programs start too
 * fast (or events were lost). Returns 1 if one started. */
static int storm_check(int64_t now, int batch) {
  if (now - win_start >= STORM_WINDOW_MS) {
    if (stormy && win_events <= STORM_EVENTS) {
      logmsg("Program start rate back to normal: watching exec events");
      stormy = 0;
    }
    win_start = now;
    win_events = (unsigned)batch;
  }

  if (!overflowed && batch <= STORM_BATCH && win_events <= STORM_EVENTS)
    return 0;
  if (!stormy)
    logwarn("Many programs starting: scanning every %d s until it calms "
            "down", FALLBACK_MS / 1000);
  stormy = 1;
  ++stat_storms;
  overflowed = 0;
  need_scan = 0;
  npending = 0; /* the scan at the end of the storm period covers them */
  stop_listening();
  storm_until = now + FALLBACK_MS;
  return 1;
}

static int usage(void) {
  fprintf(stderr, "usage: gameboostd -m GAME_ERE [-x EXCL_ERE] "
                  "[-X REAPER_EXCL_ERE] [-I APPID,...] [-e VAR,...] "
                  "[-E VAR,...]\n                  (-d SCRIPT_DIR [-f FLAG] | "
                  "-1 | -n | -t)\n       gameboostd -R PROGRAM [ARG...]\n");
  return 2;
}

/* -t: classify command lines from stdin, one per line, as
 * "[EXPECT<TAB>]CMDLINE" with EXPECT one of game, excluded, ignored (a game
 * whose AppId= is in -I), none, or game=NAME (a game whose name for the
 * status and notifications, exe=, is NAME), and print
 * "VERDICT<TAB>CMDLINE". Every line is decided twice: by the production path
 * (per-alternative literal/sequence gates, lazy regcomp) and by regexec of
 * each whole ERE; the two must agree. Covers the static classification only,
 * not exec timing, the first-check delay or the Wine rename watch.
 * Exit 0 when all agree and meet expectations, 1 on a missed expectation,
 * 2 on a fast-path/oracle disagreement (or invalid patterns). */
static const char *verdict(int game, int excl, int ignored) {
  return !game ? "none" : excl ? "excluded" : ignored ? "ignored" : "game";
}

static int classify(const char *game_pat, const char *excl_pat,
                    const char *rexcl_pat) {
  regex_t g, x, rx;
  char line[CMD_MAX + 64];
  int rc = 0;
  unsigned long lineno = 0;

  if (regcomp(&g, game_pat, REG_EXTENDED | REG_NOSUB) ||
      (excl_pat && regcomp(&x, excl_pat, REG_EXTENDED | REG_NOSUB)) ||
      (rexcl_pat && regcomp(&rx, rexcl_pat, REG_EXTENDED | REG_NOSUB)))
    return 2;

  while (fgets(line, sizeof line, stdin)) {
    ++lineno;
    size_t n = strcspn(line, "\n");
    if (!line[n] && !feof(stdin)) { /* longer than the buffer: drop the rest */
      int c;
      while ((c = getchar()) != EOF && c != '\n')
        ;
    }
    line[n] = '\0';
    if (!n || line[0] == '#')
      continue;

    char *expect = NULL, *cmd = line, *tab = strchr(line, '\t');
    if (tab) {
      *tab = '\0';
      expect = line;
      cmd = tab + 1;
    }
    n = strlen(cmd);
    if (n > CMD_MAX - 1) /* as read_cmdline_fd's single read */
      cmd[n = CMD_MAX - 1] = '\0';

    int reaper = rexcl_pat && is_reaper(cmd, n);
    int fg = set_matches(&games, cmd, n);
    int fx = set_matches(excl_for(cmd, n), cmd, n);
    int og = !regexec(&g, cmd, 0, NULL, 0);
    int ox = reaper ? !regexec(&rx, cmd, 0, NULL, 0)
                    : excl_pat && !regexec(&x, cmd, 0, NULL, 0);
    const char *v = verdict(fg, fx, is_ignored_id(appid_in(cmd, n)));
    char exe[EXE_MAX + 1];
    exe_name(cmd, n, exe);
    if (expect && !strncmp(expect, "game=", 5)) {
      if (!strcmp(v, "game") && strcmp(expect + 5, exe)) {
        printf("FAIL\tline %lu: expected exe=%s, got exe=%s\t%s\n", lineno,
               expect + 5, exe, cmd);
        if (!rc)
          rc = 1;
        continue;
      }
      expect[4] = '\0';
    }

    if (fg != og || fx != ox) {
      printf("DIFF\tline %lu: fast game=%d excl=%d, regexec game=%d excl=%d"
             "\t%s\n", lineno, fg, fx, og, ox, cmd);
      rc = 2;
    } else if (expect && strcmp(expect, v)) {
      printf("FAIL\tline %lu: expected %s, got %s\t%s\n", lineno, expect, v,
             cmd);
      if (!rc)
        rc = 1;
    } else {
      printf("%s\t%s\n", v, cmd);
    }
  }
  return rc;
}

/* -R: the unit's ExecStopPost. A daemon that exited 0 ran exit.sh itself
 * (and what that run left is restored at the next start), so nothing is
 * done. After a crash or a kill, PROGRAM runs like a hook: in a process group
 * of its own, at normal priority (the unit's SCHED_IDLE, nice 19 and idle I/O
 * reach ExecStopPost too), and with exit.sh's deadline, then SIGTERM and
 * SIGKILL; systemd's TimeoutStopSec= starts over for ExecStopPost. */
static int stop_post(char *const argv[]) {
  const char *res = getenv("SERVICE_RESULT"), *code = getenv("EXIT_CODE"),
             *st = getenv("EXIT_STATUS");
  if (res && code && st && !strcmp(res, "success") &&
      !strcmp(code, "exited") && !strcmp(st, "0"))
    return 0;

  pid_t pid = fork();
  if (pid < 0)
    return 1;
  if (pid == 0) {
    setpgid(0, 0);
    reset_priority();
    execv(argv[0], argv);
    fprintf(stderr, "gameboostd: %s: %s\n", argv[0], strerror(errno));
    _exit(127);
  }
  setpgid(pid, pid);
  int64_t start = now_ms(), deadline = start + hook_ms[H_EXIT];
  for (int stage = 0;;) {
    int wst;
    pid_t r = waitpid(pid, &wst, WNOHANG);
    if (r == pid)
      return WIFEXITED(wst) ? WEXITSTATUS(wst) : 1;
    if (r < 0)
      return 1;
    if (now_ms() >= deadline) {
      if (stage == 2) {
        fprintf(stderr, "gameboostd: %s does not end after SIGKILL\n", argv[0]);
        return 1;
      }
      fprintf(stderr, "gameboostd: %s still running: %s\n", argv[0],
              stage ? "SIGKILL" : "SIGTERM");
      kill(-pid, stage ? SIGKILL : SIGTERM);
      ++stage;
      deadline = now_ms() + HOOK_KILL_MS;
    }
    nanosleep(&(struct timespec){0, 50 * 1000000}, NULL);
  }
}

int main(int argc, char **argv) {
  const char *game_pat = NULL, *excl_pat = NULL, *rexcl_pat = NULL;
  int check_only = 0, once = 0, test = 0;

  if (argc >= 3 && !strcmp(argv[1], "-R"))
    return stop_post(argv + 2);

  for (int i = 1; i < argc; ++i) {
    if (!strcmp(argv[i], "-n"))
      check_only = 1;
    else if (!strcmp(argv[i], "-1"))
      once = 1;
    else if (!strcmp(argv[i], "-t"))
      test = 1;
    else if (i + 1 < argc && !strcmp(argv[i], "-m"))
      game_pat = argv[++i];
    else if (i + 1 < argc && !strcmp(argv[i], "-x"))
      excl_pat = argv[++i];
    else if (i + 1 < argc && !strcmp(argv[i], "-X"))
      rexcl_pat = argv[++i];
    else if (i + 1 < argc && !strcmp(argv[i], "-I")) {
      if (parse_ids(argv[++i]))
        return usage();
    } else if (i + 1 < argc && (!strcmp(argv[i], "-e") || !strcmp(argv[i], "-E"))) {
      if (add_markers(argv[i + 1], argv[i][1] == 'E'))
        return usage();
      ++i;
    } else if (i + 1 < argc && !strcmp(argv[i], "-d"))
      script_dir = argv[++i];
    else if (i + 1 < argc && !strcmp(argv[i], "-f"))
      flag_file = argv[++i];
    else
      return usage();
  }
  if (!game_pat || (!check_only && !once && !test && !script_dir))
    return usage();

  split_alts(game_pat, &games);
  if (excl_pat)
    split_alts(excl_pat, &excls);
  if (rexcl_pat) {
    split_alts(rexcl_pat, &rexcls);
    have_rexcls = 1;
  }

  if (check_only) { /* compile everything once to validate */
    regex_t r;
    if (regcomp(&r, game_pat, REG_EXTENDED | REG_NOSUB) ||
        (excl_pat && regcomp(&r, excl_pat, REG_EXTENDED | REG_NOSUB)) ||
        (rexcl_pat && regcomp(&r, rexcl_pat, REG_EXTENDED | REG_NOSUB)))
      return 2;
    for (int i = 0; i < games.n; ++i)
      if (compile_alt(&games.v[i]))
        return 2;
    for (int i = 0; i < excls.n; ++i)
      if (compile_alt(&excls.v[i]))
        return 2;
    for (int i = 0; i < rexcls.n; ++i)
      if (compile_alt(&rexcls.v[i]))
        return 2;
    return 0;
  }

  if (test)
    return classify(game_pat, excl_pat, rexcl_pat);

  self = getpid();
  procfd = open("/proc", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (procfd < 0)
    return 1;

  if (once) {
    static struct found f;
    full_scan(&f, 1);
    return 0;
  }

  setvbuf(stdout, NULL, _IONBF, 0);
  /* Game mode is decided anew; settings an earlier run left are restored
   * below if no game is running. */
  unlink(flag_file);

  /* SIGCHLD stays at SIG_DFL (SIG_IGN would reap children by itself);
   * blocked, every signal below arrives through the signalfd. */
  sigset_t ss;
  sigemptyset(&ss);
  sigaddset(&ss, SIGTERM);
  sigaddset(&ss, SIGINT);
  sigaddset(&ss, SIGCHLD);
  sigaddset(&ss, SIGUSR1);
  sigaddset(&ss, SIGUSR2);
  sigaddset(&ss, SIGHUP);
  sigprocmask(SIG_BLOCK, &ss, NULL);
  sigfd = signalfd(-1, &ss, SFD_CLOEXEC | SFD_NONBLOCK);
  if (sigfd < 0) { /* SIGTERM would stay blocked forever: let systemd retry */
    logwarn("signalfd: %s", strerror(errno));
    return 1;
  }

  sock = cn_open();
  if (sock >= 0)
    cur_mask = PROC_EVENT_EXEC;
  if (sock >= 0)
    logmsg("Watching exec events");
  else
    logmsg("Exec events unavailable: polling every %d s", FALLBACK_MS / 1000);

  scan_and_maybe_enter();
  if (state == IDLE && records_left()) {
    logmsg("Restoring settings left by an earlier run");
    state = EXITING;
    if (run_script(H_EXIT, "exit.sh", NULL) < 0)
      exit_done();
  }

  for (;;) {
    struct pollfd p[4] = {{sigfd, POLLIN, 0},
                          {-1, POLLIN, 0},
                          {-1, POLLIN, 0},
                          {-1, POLLPRI, 0}};
    int64_t now = now_ms(), wake = INT64_MAX;

    if (sock < 0) {
      if (state != GAME) /* polling for games */
        wake = now + FALLBACK_MS;
    } else if (storm_until) {
      wake = storm_until;
    } else if (npending || nwatch) {
      /* Let events queue in the socket until the next check is due:
       * one wakeup per batch instead of one per exec. While processes are
       * watched for a rename, read the queue every WATCH_POLL_MS. */
      wake = npending ? next_due() : INT64_MAX;
      if (nwatch && wake > now + WATCH_POLL_MS)
        wake = now + WATCH_POLL_MS;
    } else {
      p[1].fd = sock;
    }
    if (state == GAME) {
      p[2].fd = pidfd;
      if (pidfd < 0 && wake > now + FALLBACK_MS)
        wake = now + FALLBACK_MS;
      p[3].fd = psifd;
      int64_t fu = followup_due();
      if (fu < wake)
        wake = fu;
    }
    if (state == GRACE && grace_until < wake)
      wake = grace_until;
    if (ac_due && ac_due < wake)
      wake = ac_due;
    int64_t hd = hook_deadline();
    if (hd < wake)
      wake = hd;
    if ((need_scan && !storm_until) || track_lost) /* a storm ends with a scan */
      wake = now;
    /* Queued outside the GAME branch (another game took over, a resume or AC
     * change during the grace period): run it now. */
    if (adapt_ready())
      wake = now;

    int timeout = wake == INT64_MAX ? -1
                  : wake <= now     ? 0
                  : wake - now > 3600000 ? 3600000
                                         : (int)(wake - now);
    int r = poll(p, 4, timeout);
    if (r < 0 && errno != EINTR) {
      unsubscribe();
      return 1;
    }

    if (p[0].revents & POLLIN)
      drain_signals();
    if (got_child) {
      got_child = 0;
      reap();
    }
    if (nhooks)
      check_hook_deadlines();
    if (stopping)
      return shutdown_daemon();

    if (want_resume) {
      want_resume = 0;
      if (state == GAME || state == GRACE) {
        logmsg("Back from suspend: applying the game settings again");
        adapt_pending |= V_RESUME;
      }
    }
    if (ac_due && now_ms() >= ac_due) {
      ac_due = 0;
      if (state == GAME || state == GRACE) {
        logmsg("Power source changed: adapting the game settings");
        adapt_pending |= V_AC;
      }
    }

    if (state == GAME) {
      if ((p[2].revents & POLLIN) || track_lost ||
          (pidfd < 0 && kill(current, 0) && errno == ESRCH)) {
        on_game_exit();
        continue;
      }
      if (p[3].revents & (POLLERR | POLLNVAL))
        close_pressure(); /* the trigger went away */
      else if (p[3].revents & POLLPRI)
        on_pressure();
      run_followups();
      if (sock >= 0)
        follow_events();
      maybe_adapt();
      continue;
    }

    if (state == GRACE && now_ms() >= grace_until) {
      grace_over();
      continue;
    }

    if (sock < 0) {
      scan_and_maybe_enter();
      continue;
    }

    now = now_ms();

    if (storm_until) {
      if (now < storm_until)
        continue;
      /* Storm period over: watch events again, and scan once for anything
       * started while we weren't listening. */
      storm_until = 0;
      win_start = now;
      win_events = 0;
      resume_watch();
      scan_and_maybe_enter();
      continue;
    }

    int batch = drain_events();
    if (storm_check(now, batch))
      continue;

    if (nwatch)
      expire_watch(now);
    if (check_pending() || need_scan)
      scan_and_maybe_enter();
  }
}
