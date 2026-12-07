/* gameboost-pageout: move processes' private anonymous memory to swap.
 *
 *   gameboost-pageout PID...
 *
 * Run by start.sh's pageout_steam_helper (adapt.sh's "pageout" verb) on
 * Steam's web helper. Each PID's private, writable, anonymous mappings (no
 * path, [heap] or a named [anon:...] in /proc/PID/maps) are paged out with
 * process_madvise(MADV_PAGEOUT), into zram. Pages the process touches again
 * fault back in; pages shared with other processes are left alone by the
 * kernel.
 *
 * Best effort and silent: a PID that is not a number, is gone, or vanishes
 * midway is skipped, a call the kernel rejects is not retried, and the exit
 * status is always 0. A C helper rather than a script: it runs during play,
 * and an interpreter's startup would cost more than the few syscalls it
 * makes.
 */
#define _GNU_SOURCE
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <unistd.h>

#ifndef SYS_pidfd_open
#define SYS_pidfd_open 434
#endif
#ifndef SYS_process_madvise
#define SYS_process_madvise 440
#endif
#ifndef MADV_PAGEOUT
#define MADV_PAGEOUT 21
#endif

/* The kernel silently cuts one call's total length at ~2 GiB; stay below. */
#define CHUNK (1UL << 30)

struct region {
  unsigned long start, len;
};

static int is_space(char c) {
  return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' ||
         c == '\f';
}

/* wanted LINE: LINE is a private, writable, anonymous mapping; its range
 * goes to *r. Fields: "START-END PERMS OFFSET DEV INODE [PATH]", PATH being
 * the rest of the line (it may contain blanks). */
static int wanted(char *line, struct region *r) {
  char *field[5], *p = line, *end, *path;
  unsigned long start, stop;
  size_t n;
  int i;

  for (i = 0; i < 5; i++) {
    while (is_space(*p))
      p++;
    if (!*p)
      break;
    field[i] = p;
    while (*p && !is_space(*p))
      p++;
    if (*p)
      *p++ = '\0';
  }
  if (i < 2)
    return 0;
  if (strlen(field[1]) < 4 || field[1][1] != 'w' || field[1][3] != 'p')
    return 0;

  path = p;
  while (is_space(*path))
    path++;
  n = strlen(path);
  while (n && is_space(path[n - 1]))
    path[--n] = '\0';
  if (*path && strcmp(path, "[heap]") && strncmp(path, "[anon:", 6))
    return 0;

  start = strtoul(field[0], &end, 16);
  if (*end != '-')
    return 0;
  stop = strtoul(end + 1, NULL, 16);
  if (stop <= start)
    return 0;
  r->start = start;
  r->len = stop - start;
  return 1;
}

/* pageout PID: page out PID's regions; quietly nothing if it is gone. */
static void pageout(const char *arg) {
  struct region *regs = NULL, r, *grown;
  size_t n = 0, cap = 0, i;
  unsigned long off;
  char path[32], *line = NULL, *end;
  size_t linecap = 0;
  struct iovec iov;
  long pid;
  FILE *f;
  int fd;

  if (*arg < '0' || *arg > '9')
    return;
  pid = strtol(arg, &end, 10);
  if (*end || pid <= 0 || pid > INT_MAX)
    return;

  /* The whole list first, then the pidfd: maps is read while the process
   * runs, and pidfd_open fails for a PID that vanished meanwhile. */
  snprintf(path, sizeof path, "/proc/%ld/maps", pid);
  f = fopen(path, "re");
  if (!f)
    return;
  while (getline(&line, &linecap, f) >= 0) {
    if (!wanted(line, &r))
      continue;
    if (n == cap) {
      cap = cap ? 2 * cap : 64;
      grown = realloc(regs, cap * sizeof *regs);
      if (!grown)
        break;
      regs = grown;
    }
    regs[n++] = r;
  }
  /* A read error (the process exited while maps was read) skips the PID. */
  if (ferror(f))
    n = 0;
  fclose(f);
  free(line);

  fd = n ? (int)syscall(SYS_pidfd_open, (int)pid, 0) : -1;
  if (fd >= 0) {
    /* One region per call: the kernel stops a call at the first range it
     * rejects (mlocked, or unmapped since maps was read), skipping the
     * rest. */
    for (i = 0; i < n; i++)
      for (off = 0; off < regs[i].len; off += CHUNK) {
        iov.iov_base = (void *)(regs[i].start + off);
        iov.iov_len = regs[i].len - off < CHUNK ? regs[i].len - off : CHUNK;
        syscall(SYS_process_madvise, fd, &iov, 1UL, MADV_PAGEOUT, 0U);
      }
    close(fd);
  }
  free(regs);
}

int main(int argc, char **argv) {
  int i;
  for (i = 1; i < argc; i++)
    pageout(argv[i]);
  return 0;
}
