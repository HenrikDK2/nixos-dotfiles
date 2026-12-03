/* gameboostd: event-driven game detector for GameBoost.
 *
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] [-X REAPER_EXCLUDE_ERE] -d SCRIPT_DIR [-f FLAG_FILE]
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] -1     one scan, print matches
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] -n     validate patterns, exit
 *   gameboostd -m GAME_ERE [-x EXCLUDE_ERE] -t     classify stdin lines
 *
 * Instead of reading every /proc/PID/cmdline on a timer, it subscribes to the
 * kernel's exec events (netlink proc connector) and only looks at processes
 * that just started a new program. While a game runs it unsubscribes and
 * sleeps on a pidfd until the game exits, so it never wakes up during play.
 * A Wine process is re-checked when it renames itself to the game's .exe
 * (rename events are requested only while such a process is pending).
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

static const char *script_dir, *flag_file = "/run/gameboost/running.flag";
static int sock = -1, sigfd = -1, pidfd = -1;
static pid_t current, start_pid;
/* A child may be running or unreaped (at start: any inherited across exec). */
static int children = 1;
static int game_mode, need_scan;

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

static void logmsg(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logmsg(const char *fmt, ...) {
  char b[CMD_MAX + 128];
  va_list ap;
  va_start(ap, fmt);
  int n = vsnprintf(b, sizeof b - 1, fmt, ap);
  va_end(ap);
  if (n < 0)
    return;
  if (n > (int)sizeof b - 2)
    n = sizeof b - 2;
  b[n++] = '\n';
  for (char *p = b; p < b + n; ++p) /* show Windows paths with '/' */
    if (*p == '\\')
      *p = '/';
  (void)!write(1, b, (size_t)n);
}

/* Run a helper script at normal priority (we run SCHED_IDLE / nice 19 / idle
 * I/O, which children would otherwise inherit and starve under game load).
 * The vfork child shares our memory until execv, so it makes only raw
 * syscalls (sigprocmask, sched_setscheduler, setpriority, ioprio_set, execv)
 * and touches no libc state: the same shape as glibc's posix_spawn. */
static pid_t spawn(char *const argv[]) {
  pid_t pid = vfork();
  if (pid == 0) {
    struct sched_param sp = {0};
    sigset_t none;
    sigemptyset(&none);
    sigprocmask(SIG_SETMASK, &none, NULL);
    sched_setscheduler(0, SCHED_OTHER, &sp);
    setpriority(PRIO_PROCESS, 0, 0);
    syscall(SYS_ioprio_set, 1 /* WHO_PROCESS */, 0, (2 << 13) | 4 /* BE 4 */);
    execv(argv[0], argv);
    _exit(127);
  }
  if (pid > 0)
    children = 1;
  return pid;
}

static void run_script(const char *name, const char *arg) {
  char path[4096];
  snprintf(path, sizeof path, "%s/%s", script_dir, name);
  char *argv[] = {path, (char *)arg, NULL};
  spawn(argv);
}

/* Called on every wakeup: skip the waitpid() once none are left. */
static void reap(void) {
  pid_t p;
  if (!children)
    return;
  while ((p = waitpid(-1, NULL, WNOHANG)) > 0)
    if (p == start_pid)
      start_pid = 0;
  if (p < 0 && errno == ECHILD)
    children = 0;
}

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
 * or missing while game mode lasts. */
static time_t mode_since;

static void write_flag(pid_t pid, const char *cmd) {
  char tmp[4096];
  const char *a = strstr(cmd, "AppId=");
  long appid = a ? strtol(a + 6, NULL, 10) : 0;

  snprintf(tmp, sizeof tmp, "%s.tmp", flag_file);
  int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
  if (fd >= 0) {
    dprintf(fd, "pid=%d\nsince=%lld\nappid=%ld\ncmd=%s\n", (int)pid,
            (long long)mode_since, appid, cmd);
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

static void enter_game_mode(struct found *f) {
  logmsg("Detected game process: PID=%d, CMD='%s'", (int)f->pid[0],
         f->first_cmd);

  mode_since = time(NULL);
  write_flag(f->pid[0], f->first_cmd);

  /* start.sh PID... */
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
  start_pid = spawn(argv);
  run_script("notify.sh", "Switching to performance mode");

  game_mode = 1;
  npending = 0;
  stop_listening(); /* no events during play */
  track(f->pid[0]);
}

static void leave_game_mode(void) {
  if (start_pid > 0) {
    kill(start_pid, SIGTERM); /* still applying settings: stop it */
    waitpid(start_pid, NULL, 0);
    start_pid = 0;
  }
  unlink(flag_file);
  run_script("exit.sh", NULL);
  run_script("notify.sh", "Switching to power-saving mode");
  game_mode = 0;
  current = 0;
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

    if (!game_mode) /* else: stale events queued before IGNORE */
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

static void scan_and_maybe_enter(void) {
  static struct found f;
  need_scan = 0;
  full_scan(&f, 0);
  if (f.n)
    enter_game_mode(&f);
}

/* The tracked game exited (or vanished): follow another game or stop. */
static void on_game_exit(void) {
  static struct found f;

  logmsg("Game process ended: PID=%d", (int)current);
  if (pidfd >= 0)
    close(pidfd), pidfd = -1;

  /* Listen before scanning so nothing exec'd in between is missed. */
  if (sock >= 0) {
    listen_for(PROC_EVENT_EXEC);
    game_mode = 0; /* drain_events keeps events from here on */
    (void)drain_events();
    game_mode = 1;
  }

  need_scan = 0;
  full_scan(&f, 0);
  if (f.n) {
    logmsg("Switched tracking to another game: PID=%d, CMD='%s'",
           (int)f.pid[0], f.first_cmd);
    write_flag(f.pid[0], f.first_cmd);
    stop_listening();
    npending = 0;
    track(f.pid[0]);
  } else {
    leave_game_mode();
  }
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

/* ------------------------------------------------------------------------- */

static int usage(void) {
  fprintf(stderr, "usage: gameboostd -m GAME_ERE [-x EXCL_ERE] "
                  "[-X REAPER_EXCL_ERE] (-d SCRIPT_DIR [-f FLAG] | -1 | -n | "
                  "-t)\n");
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

int main(int argc, char **argv) {
  const char *game_pat = NULL, *excl_pat = NULL, *rexcl_pat = NULL;
  int check_only = 0, once = 0, test = 0;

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
  unlink(flag_file);

  sigset_t ss;
  sigemptyset(&ss);
  sigaddset(&ss, SIGTERM);
  sigaddset(&ss, SIGINT);
  sigprocmask(SIG_BLOCK, &ss, NULL);
  sigfd = signalfd(-1, &ss, SFD_CLOEXEC);
  if (sigfd < 0) { /* SIGTERM would stay blocked forever: let systemd retry */
    logmsg("signalfd: %s", strerror(errno));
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

  for (;;) {
    struct pollfd p[2] = {{sigfd, POLLIN, 0}, {-1, POLLIN, 0}};
    int timeout = -1;

    if (game_mode) {
      p[1].fd = pidfd;
      if (pidfd < 0)
        timeout = FALLBACK_MS;
    } else if (sock < 0) {
      timeout = FALLBACK_MS;
    } else if (storm_until) {
      int64_t d = storm_until - now_ms();
      timeout = d < 0 ? 0 : (int)d;
    } else if (npending || nwatch) {
      /* Let events queue in the socket until the next check is due:
       * one wakeup per batch instead of one per exec. While processes are
       * watched for a rename, read the queue every WATCH_POLL_MS. */
      int64_t d = npending ? next_due() - now_ms() : INT64_MAX;
      if (nwatch && d > WATCH_POLL_MS)
        d = WATCH_POLL_MS;
      timeout = d < 0 ? 0 : (int)d;
    } else {
      p[1].fd = sock;
    }

    if (need_scan)
      timeout = 0;

    int r = poll(p, 2, timeout);
    if (r < 0 && errno != EINTR) {
      unsubscribe();
      return 1;
    }

    if (p[0].revents & POLLIN) {
      logmsg("Stopping: %lu exec events, %lu renames, %lu checks, "
             "%lu full scans, %lu storm periods",
             stat_events, stat_renames, stat_checks, stat_scans, stat_storms);
      if (game_mode) { /* restore power settings on shutdown */
        leave_game_mode();
        while (wait(NULL) > 0 || errno == EINTR)
          ;
      }
      unsubscribe();
      return 0;
    }

    reap();

    if (game_mode) {
      if ((p[1].revents & POLLIN) || need_scan ||
          (pidfd < 0 && kill(current, 0) && errno == ESRCH))
        on_game_exit();
      continue;
    }

    if (sock < 0) {
      scan_and_maybe_enter();
      continue;
    }

    int64_t now = now_ms();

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
        logmsg("Many programs starting: scanning every %d s until it calms "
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
