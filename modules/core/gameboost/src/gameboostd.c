/* gameboostd: event-driven game detector for GameBoost.
 *
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] [-X REAPER_EXCLUDE_ERE] -d SCRIPT_DIR [-f FLAG_FILE]
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] -1     one scan, print matches
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] -n     validate patterns, exit
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] -t     classify stdin lines
 *   gameboostd -R PROGRAM [ARG...]                 ExecStopPost: run PROGRAM
 *                                                  (exit.sh) unless the daemon
 *                                                  stopped cleanly
 *
 * Instead of reading every /proc/PID/cmdline on a timer, it subscribes to the
 * kernel's exec events (netlink proc connector) and only looks at processes
 * that just started a new program. While a game runs it unsubscribes and
 * sleeps on a pidfd until the game exits, so it never wakes up during play.
 * A Wine process is re-checked when it renames itself to the game's .exe
 * (rename events are requested only while such a process is pending).
 *
 * Hooks in SCRIPT_DIR, each in a process group of its own and bounded by a
 * deadline: start.sh PID... when game mode starts (--rebase PID... when
 * another game takes over, --resume after suspend), exit.sh when it ends,
 * notify.sh MESSAGE for both. Game mode ends GRACE_MS after the last game, so
 * a launcher handing over to its game is no mode switch, and exit.sh never
 * runs alongside start.sh (states: see "State" below).
 *
 * Fallbacks: no proc connector (e.g. non-root, container) -> full scan every
 * FALLBACK_MS; no pidfd_open (< Linux 5.3) -> kill(pid, 0) every FALLBACK_MS.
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
};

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

      if (n <= 0 || !is_game(cmd, (size_t)n))
        continue;

      if (print)
        printf("%ld\t%s\n", pid, cmd);
      if (f->n == 0)
        snprintf(f->first_cmd, sizeof f->first_cmd, "%s", cmd);
      if (f->n < MAX_FOUND)
        f->pid[f->n++] = (pid_t)pid;
    }
  }

  flush_closes(lo, &pending, &use_close_range);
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

static void stop_listening(void) {
  if (sock >= 0)
    cn_control(sock, PROC_CN_MCAST_IGNORE, 0);
  cur_mask = 0;
  nwatch = 0;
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
enum { H_START, H_REBASE, H_RESUME, H_EXIT, H_NOTIFY, H_STUCK };
static const char *const hook_name[] = {
    "start.sh", "start.sh --rebase", "start.sh --resume",
    "exit.sh",  "notify.sh",         "hook"};
/* start.sh stays for its follow-ups (the last one at +90 s). */
static const int hook_ms[] = {120000, 120000, 30000, 8000, 5000, 0};
#define HOOK_MAX 8
#define HOOK_KILL_MS 2000
#define STOP_WAIT_MS 500 /* start.sh: SIGTERM -> SIGKILL -> given up */

static struct {
  pid_t pid; /* also its process group */
  int kind, stage, quiet;
  int64_t started, deadline;
} hooks[HOOK_MAX];
static int nhooks;

/* Process groups of start.sh runs of this game mode: their background jobs
 * (freeze, reclaim, desktop trims, pageout) can outlive start.sh itself.
 * A leader that ended is left a zombie (seen with WNOWAIT) until the groups
 * are stopped, so its PID, the group's number, can't be reused by an
 * unrelated process group in the meantime. */
#define GROUPS_MAX 8
static pid_t start_groups[GROUPS_MAX];
static int ngroups, npinned;
static unsigned char pinned[GROUPS_MAX]; /* leader ended, not yet reaped */

static time_t mode_since;
static long cur_appid;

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

static int is_start_kind(int kind) {
  return kind == H_START || kind == H_REBASE || kind == H_RESUME;
}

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
  if (is_start_kind(kind)) {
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

/* start.sh [--rebase] PID... */
static void run_start(int kind, struct found *f) {
  char path[4096], pids[MAX_FOUND][12];
  char *argv[MAX_FOUND + 3];
  int argc = 0;
  snprintf(path, sizeof path, "%s/start.sh", script_dir);
  argv[argc++] = path;
  if (kind == H_REBASE)
    argv[argc++] = "--rebase";
  for (int i = 0; i < f->n; ++i) {
    snprintf(pids[i], sizeof pids[i], "%d", (int)f->pid[i]);
    argv[argc++] = pids[i];
  }
  argv[argc] = NULL;
  spawn(kind, argv);
}

static void exit_done(void);

/* Log how a hook ended: only failures, and not the runs we stopped. */
static int on_reaped(pid_t pid, int st) {
  int i = 0;
  while (i < nhooks && hooks[i].pid != pid)
    ++i;
  if (i == nhooks)
    return 0; /* not a hook (inherited across exec) */

  double secs = (double)(now_ms() - hooks[i].started) / 1000;
  const char *name = hook_name[hooks[i].kind];
  if (hooks[i].quiet)
    ;
  else if (WIFEXITED(st) && WEXITSTATUS(st) == 127)
    logwarn("%s exited 127 after %.1f s (exec failed or command not found)",
            name, secs);
  else if (WIFEXITED(st) && WEXITSTATUS(st))
    logwarn("%s exited %d after %.1f s", name, WEXITSTATUS(st), secs);
  else if (WIFSIGNALED(st))
    logwarn("%s killed by signal %d after %.1f s", name, WTERMSIG(st), secs);

  int kind = hooks[i].kind;
  hooks[i] = hooks[--nhooks];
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

/* Stop the leader of a running start.sh --rebase (another rebase: its
 * follow-ups are for the old processes). Their background jobs go on. The
 * first start.sh and a --resume are left to finish: they apply the system
 * settings, which a rebase doesn't. */
static void stop_start_leaders(void) {
  for (int i = 0; i < nhooks; ++i)
    if (hooks[i].kind == H_REBASE) {
      hooks[i].quiet = 1;
      kill(hooks[i].pid, SIGTERM);
    }
}

/* The end of game mode: stop every start.sh group of it and wait (bounded)
 * for the runs to end, so exit.sh never runs alongside one. A trim killed
 * midway is restored all the same: its effects are recorded first. */
static void stop_start_groups(void) {
  for (int g = 0; g < ngroups; ++g)
    kill(-start_groups[g], SIGTERM);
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

/* ------------------------------------------------------------------------- */
/* Game mode                                                                 */
/* ------------------------------------------------------------------------- */

static void track(pid_t pid) {
  if (pidfd >= 0)
    close(pidfd);
  current = pid;
  pidfd = (int)syscall(SYS_pidfd_open, pid, 0); /* -1 -> kill(0) polling */
  if (pidfd < 0 && errno == ESRCH)
    need_scan = 1; /* already gone: re-check right away */
}

/* The flag file marks game mode (auto-upgrade and the maintenance gate only
 * test that it exists) and holds what gameboost-status shows:
 *   pid=  since=  appid=  cmd=
 * Written to a temporary file and renamed, so it never appears half-written
 * or missing while game mode lasts. The daemon creates it; exit.sh removes
 * it once the restore that matters is done (the daemon again as a backstop
 * after exit.sh, and at startup). */
static void write_flag(pid_t pid, const char *cmd) {
  char tmp[4096];
  const char *a = strstr(cmd, "AppId=");
  cur_appid = a ? strtol(a + 6, NULL, 10) : 0;

  snprintf(tmp, sizeof tmp, "%s.tmp", flag_file);
  int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
  if (fd >= 0) {
    dprintf(fd, "pid=%d\nsince=%lld\nappid=%ld\ncmd=%s\n", (int)pid,
            (long long)mode_since, cur_appid, cmd);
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

/* Tracking only: no exec events during play. */
static void play(struct found *f) {
  state = GAME;
  npending = 0;
  storm_until = 0;
  stop_listening();
  track(f->pid[0]);
}

static void enter_game_mode(struct found *f) {
  mode_since = time(NULL);
  write_flag(f->pid[0], f->first_cmd);
  logmsg("Detected game process: PID=%d, CMD='%s' session=%lld appid=%ld",
         (int)f->pid[0], f->first_cmd, (long long)mode_since, cur_appid);
  run_start(H_START, f);
  notify("Switching to performance mode");
  play(f);
}

/* Another game, or the same one again within the grace window: game mode
 * goes on. The per-process boost is applied to the new processes (start.sh
 * --rebase); nothing is restored, and nobody is notified. */
static void resume_game(struct found *f, const char *what) {
  write_flag(f->pid[0], f->first_cmd);
  logmsg("%s: PID=%d, CMD='%s' session=%lld appid=%ld", what, (int)f->pid[0],
         f->first_cmd, (long long)mode_since, cur_appid);
  stop_start_leaders();
  run_start(H_REBASE, f);
  play(f);
}

static void leave_game_mode(void) {
  logmsg("Leaving game mode: session=%lld appid=%ld", (long long)mode_since,
         cur_appid);
  if (pidfd >= 0)
    close(pidfd), pidfd = -1;
  current = 0;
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
  static const char *const names[] = {"state", "cups", "frozen", "desktop"};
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

static void queue_check(pid_t pid, int64_t due, int64_t deadline) {
  if (npending == MAX_PENDING) {
    overflowed = 1; /* storm mode takes over */
    return;
  }
  pending[npending].pid = pid;
  pending[npending].tries = 0;
  pending[npending].due = due;
  pending[npending].deadline = deadline;
  ++npending;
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
  if (!nwatch)
    listen_for(PROC_EVENT_EXEC);
}

/* Returns 1 if TGID is newly watched (COMM events are on from here). */
static int watch_add(pid_t tgid, int64_t deadline) {
  if (watched(tgid) >= 0 || nwatch == WATCH_MAX)
    return 0;
  watch[nwatch].tgid = tgid;
  watch[nwatch].queued = 0;
  watch[nwatch].deadline = deadline;
  ++nwatch;
  listen_for(PROC_EVENT_EXEC | PROC_EVENT_COMM);
  return 1;
}

/* A thread of TGID was renamed. Wine's preloader first names the process
 * "wine"/"wine64" before its own argv is rewritten, so that one is skipped;
 * the next rename comes after the final cmdline is in place. */
static void on_rename(pid_t tgid, const char *comm) {
  ++stat_renames;
  int i = watched(tgid);
  if (i < 0 || watch[i].queued || !strncmp(comm, "wine", 4))
    return;
  watch[i].queued = 1; /* one check per batch of renames */
  queue_check(tgid, 0, watch[i].deadline);
}

/* Renames are coming in faster than the socket queue can hold (thread
 * naming bursts). Lost renames are not an exec storm: stop watching renames,
 * re-check each watched process later (it is watched again then if its
 * deadline has not passed), and let a full scan catch any exec events lost
 * with them. */
static void give_up_renames(int64_t now) {
  for (int i = 0; i < nwatch; ++i)
    queue_check(watch[i].tgid, now + WATCH_FULL_RETRY_MS, watch[i].deadline);
  nwatch = 0;
  listen_for(PROC_EVENT_EXEC);
  need_scan = 1;
  logmsg("Too many thread renames: re-checking Wine processes in %d s",
         WATCH_FULL_RETRY_MS / 1000);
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

    if (state != GAME) /* else: stale events queued before IGNORE */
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
        hit |= n > 0 && is_game(cmd, (size_t)n);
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

static int64_t next_due(void) {
  int64_t d = INT64_MAX;
  for (int i = 0; i < npending; ++i)
    if (pending[i].due < d)
      d = pending[i].due;
  return d;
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

  /* Listen before scanning so nothing exec'd in between is missed. */
  state = GRACE; /* drain_events keeps events from here on */
  if (sock >= 0) {
    listen_for(PROC_EVENT_EXEC);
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
         "%lu full scans, %lu storm periods",
         stat_events, stat_renames, stat_checks, stat_scans, stat_storms);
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

static int usage(void) {
  fprintf(stderr, "usage: gameboostd -m GAME_ERE [-x EXCL_ERE] "
                  "[-X REAPER_EXCL_ERE] (-d SCRIPT_DIR [-f FLAG] | -1 | -n | "
                  "-t)\n       gameboostd -R PROGRAM [ARG...]\n");
  return 2;
}

/* -t: classify command lines from stdin, one per line, as
 * "[EXPECT<TAB>]CMDLINE" with EXPECT one of game, excluded, none, and print
 * "VERDICT<TAB>CMDLINE". Every line is decided twice: by the production path
 * (per-alternative literal/sequence gates, lazy regcomp) and by regexec of
 * each whole ERE; the two must agree. Covers the static classification only,
 * not exec timing, the first-check delay or the Wine rename watch.
 * Exit 0 when all agree and meet expectations, 1 on a missed expectation,
 * 2 on a fast-path/oracle disagreement (or invalid patterns). */
static const char *verdict(int game, int excl) {
  return !game ? "none" : excl ? "excluded" : "game";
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
    const char *v = verdict(fg, fx);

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
    else if (i + 1 < argc && !strcmp(argv[i], "-d"))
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
    struct pollfd p[2] = {{sigfd, POLLIN, 0}, {-1, POLLIN, 0}};
    int64_t now = now_ms(), wake = INT64_MAX;

    if (state == GAME) {
      p[1].fd = pidfd;
      if (pidfd < 0)
        wake = now + FALLBACK_MS;
    } else if (sock < 0) {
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
    if (state == GRACE && grace_until < wake)
      wake = grace_until;
    int64_t hd = hook_deadline();
    if (hd < wake)
      wake = hd;
    if (need_scan && !storm_until) /* a storm ends with a scan anyway */
      wake = now;

    int timeout = wake == INT64_MAX ? -1
                  : wake <= now     ? 0
                  : wake - now > 3600000 ? 3600000
                                         : (int)(wake - now);
    int r = poll(p, 2, timeout);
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
      if ((state == GAME || state == GRACE) && !has_hook(H_RESUME)) {
        logmsg("Back from suspend: applying the game settings again");
        run_script(H_RESUME, "start.sh", "--resume");
      }
    }

    if (state == GAME) {
      if ((p[1].revents & POLLIN) || need_scan ||
          (pidfd < 0 && kill(current, 0) && errno == ESRCH))
        on_game_exit();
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
      listen_for(PROC_EVENT_EXEC);
      scan_and_maybe_enter();
      continue;
    }

    int batch = drain_events();

    if (now - win_start >= STORM_WINDOW_MS) {
      if (stormy && win_events <= STORM_EVENTS) {
        logmsg("Program start rate back to normal: watching exec events");
        stormy = 0;
      }
      win_start = now;
      win_events = (unsigned)batch;
    }

    if (overflowed || batch > STORM_BATCH || win_events > STORM_EVENTS) {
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
      continue;
    }

    if (nwatch)
      expire_watch(now);
    if (check_pending() || need_scan)
      scan_and_maybe_enter();
  }
}
