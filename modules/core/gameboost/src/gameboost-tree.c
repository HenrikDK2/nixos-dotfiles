/* gameboost-tree: a process tree, as start.sh's tree_pids walks it.
 *
 *   gameboost-tree ROOT...
 *
 * Prints, one per line, each ROOT whose /proc/ROOT exists (in argument order,
 * duplicates kept), then breadth-first the children of every PID printed, in
 * the order of the glob /proc/[0-9]* (by name, as strings). tree_pids runs it
 * several times per game and on every memory reclaim, with a few hundred
 * processes; its bash walk is the fallback and the reference: the output is
 * the same, quirks included.
 *
 * The parent is the 4th field of /proc/PID/stat, after the LAST ") " (comm
 * may contain spaces, ")" or newlines), parsed from the line as bash's
 * `read -r -d ''` leaves it: up to the first NUL, blanks trimmed at both
 * ends. A PID whose stat can't be opened or read (gone meanwhile) takes the
 * parent of the PID before it in glob order, as the bash loop's stale line
 * does. The helper's own PID, which the bash walk can't see, is left out:
 * the one /proc/self names, as /proc may be mounted from another PID
 * namespace than the caller's (none if the helper has no PID in it);
 * getpid() if self is no link to a plain PID (a /proc that isn't procfs).
 *
 * Exit status 1 with nothing printed for anything the walk can't mirror
 * exactly: a ROOT that is not a plain PID, a /proc name that isn't one, a
 * stat line longer than the kernel writes, an output that would exceed
 * ROOTS x (PROCESSES + 1) lines (a parent loop, from a PID reused during the
 * walk), no memory. tree_pids then walks /proc itself. Memory is proportional
 * to the process count (and the output) only.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/magic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <unistd.h>

/* The kernel's stat line is about 1.2 KB at most (comm up to 64 bytes, 50
 * numeric fields). */
#define STAT_MAX 4096

struct proc {
  int pid;
  int ppid; /* -1: none (unparsable, or a parent no PID can match) */
  char name[12];
};

static struct proc *procs;
static size_t nprocs;

static void fail(void) { exit(1); }

static void *grow(void *p, size_t *cap, size_t size) {
  size_t n = *cap ? *cap * 2 : 256;
  if (n < *cap || n > SIZE_MAX / size)
    fail();
  p = realloc(p, n * size);
  if (!p)
    fail();
  *cap = n;
  return p;
}

/* plain_pid S LEN: S is a PID's canonical name (digits, no leading zero
 * unless "0", within int); its value, or -1. */
static long plain_pid(const char *s, size_t len) {
  long v = 0;
  size_t i;

  if (len == 0 || len > 10 || (len > 1 && s[0] == '0'))
    return -1;
  for (i = 0; i < len; i++) {
    if (s[i] < '0' || s[i] > '9')
      return -1;
    v = v * 10 + (s[i] - '0');
  }
  return v > INT_MAX ? -1 : v;
}

static int is_blank(char c) { return c == ' ' || c == '\t' || c == '\n'; }

/* parse_ppid BUF LEN: the parent in a stat line, as tree_pids parses it;
 * -1 if none. */
static int parse_ppid(char *buf, size_t len) {
  char *s = buf, *end, *nul, *rest = NULL, *tok, *p;
  size_t i;
  int digits = 1;
  long v;

  nul = memchr(buf, '\0', len); /* read -d '' stops there */
  end = nul ? nul : buf + len;
  while (s < end && is_blank(*s))
    s++;
  while (end > s && is_blank(end[-1]))
    end--;

  /* ${line%") "*}: from the last ") ". */
  for (i = (size_t)(end - s); i >= 2; i--)
    if (s[i - 2] == ')' && s[i - 1] == ' ') {
      rest = s + i;
      break;
    }
  if (!rest)
    return -1;

  /* ${rest#* }, then ${ppid%% *}. */
  p = memchr(rest, ' ', (size_t)(end - rest));
  tok = p ? p + 1 : rest;
  p = memchr(tok, ' ', (size_t)(end - tok));
  if (p)
    end = p;
  if (tok == end)
    return -1;
  for (p = tok; p < end; p++)
    if (*p < '0' || *p > '9')
      digits = 0;
  /* [[ $ppid == +([0-9]) ]]; a parent written otherwise ("007") is a key
   * no PID matches. */
  if (!digits)
    return -1;
  v = plain_pid(tok, (size_t)(end - tok));
  return (int)v;
}

/* read_stat DIR NAME BUF: the length of NAME's stat in BUF, or -1 if it
 * can't be opened or read. */
static long read_stat(int dir, const char *name, char *buf) {
  char path[32], extra[64];
  size_t len = 0;
  ssize_t r;
  int fd;

  snprintf(path, sizeof path, "%s/stat", name);
  fd = openat(dir, path, O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return -1;
  for (;;) {
    if (len == STAT_MAX) {
      r = read(fd, extra, sizeof extra);
      if (r > 0)
        fail(); /* longer than the kernel writes */
    } else {
      r = read(fd, buf + len, STAT_MAX - len);
    }
    if (r < 0) {
      close(fd);
      return -1;
    }
    if (r == 0)
      break;
    len += (size_t)r;
  }
  close(fd);
  return (long)len;
}

/* own_pid DIR: the helper's PID in the /proc open as DIR; -1 if it has
 * none there. */
static int own_pid(int dir) {
  char link[16];
  struct statfs fs;
  ssize_t n;
  long v;

  n = readlinkat(dir, "self", link, sizeof link);
  if (n > 0 && (size_t)n < sizeof link) {
    v = plain_pid(link, (size_t)n);
    if (v > 0)
      return (int)v;
  }
  /* procfs's self is missing only from outside its PID namespace. */
  if (n < 0 && errno == ENOENT && !fstatfs(dir, &fs) &&
      fs.f_type == PROC_SUPER_MAGIC)
    return -1;
  return (int)getpid();
}

static int by_name(const void *a, const void *b) {
  return strcmp(((const struct proc *)a)->name, ((const struct proc *)b)->name);
}

/* Child lists: indexes into procs, by parent, then by glob order. */
static int by_parent(const void *a, const void *b) {
  size_t i = *(const size_t *)a, j = *(const size_t *)b;
  if (procs[i].ppid != procs[j].ppid)
    return procs[i].ppid < procs[j].ppid ? -1 : 1;
  return i < j ? -1 : i > j;
}

int main(int argc, char **argv) {
  static char buf[STAT_MAX];
  size_t cap = 0, *kids = NULL, nkids = 0, qcap = 0, nq = 0, i, lo, hi,
         mid, limit, nroots = 0;
  int dir, prev = -1, *queue = NULL, self;
  struct dirent *e;
  struct stat st;
  DIR *d;
  long v, len;

  dir = open("/proc", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (dir < 0 || !(d = fdopendir(dup(dir))))
    fail();
  self = own_pid(dir);
  while ((e = readdir(d))) {
    if (e->d_name[0] < '0' || e->d_name[0] > '9')
      continue;
    len = (long)strnlen(e->d_name, sizeof procs->name);
    v = plain_pid(e->d_name, (size_t)len);
    if (v < 0)
      fail();
    if (v == self)
      continue;
    if (nprocs == cap)
      procs = grow(procs, &cap, sizeof *procs);
    procs[nprocs].pid = (int)v;
    memcpy(procs[nprocs].name, e->d_name, (size_t)len + 1);
    nprocs++;
  }
  closedir(d);
  if (nprocs)
    qsort(procs, nprocs, sizeof *procs, by_name);

  for (i = 0; i < nprocs; i++) {
    len = read_stat(dir, procs[i].name, buf);
    if (len >= 0)
      prev = parse_ppid(buf, (size_t)len);
    procs[i].ppid = prev;
  }

  kids = malloc((nprocs ? nprocs : 1) * sizeof *kids);
  if (!kids)
    fail();
  for (i = 0; i < nprocs; i++)
    if (procs[i].ppid >= 0)
      kids[nkids++] = i;
  if (nkids)
    qsort(kids, nkids, sizeof *kids, by_parent);

  for (i = 1; i < (size_t)argc; i++) {
    v = plain_pid(argv[i], strlen(argv[i]));
    if (v < 0)
      fail();
    if (v == self || fstatat(dir, argv[i], &st, 0) || !S_ISDIR(st.st_mode))
      continue;
    if (nq == qcap)
      queue = grow(queue, &qcap, sizeof *queue);
    queue[nq++] = (int)v;
    nroots++;
  }
  if (nroots > SIZE_MAX / (nprocs + 1))
    fail();
  limit = nroots * (nprocs + 1);

  for (i = 0; i < nq; i++) {
    lo = 0;
    hi = nkids;
    while (lo < hi) {
      mid = lo + (hi - lo) / 2;
      if (procs[kids[mid]].ppid < queue[i])
        lo = mid + 1;
      else
        hi = mid;
    }
    for (; lo < nkids && procs[kids[lo]].ppid == queue[i]; lo++) {
      if (nq == limit)
        fail();
      if (nq == qcap)
        queue = grow(queue, &qcap, sizeof *queue);
      queue[nq++] = procs[kids[lo]].pid;
    }
  }

  for (i = 0; i < nq; i++)
    printf("%d\n", queue[i]);
  return fflush(stdout) || ferror(stdout) ? 1 : 0;
}
