// nix-ld-run COMMAND [ARGS...]
//
// Runs COMMAND, first setting LD_LIBRARY_PATH to nix-ld's library directory when
// COMMAND is an ELF binary outside /nix/store whose interpreter is a Nix glibc.
// Such binaries ignore nix-ld and only find dlopen()ed libraries through the
// environment. Everything else is executed untouched. No forks, no shell.
#include <elf.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define STORE "/nix/store/"
#define LIBS "/run/current-system/sw/share/nix-ld/lib"

static int in_store(const char *p) { return strncmp(p, STORE, sizeof(STORE) - 1) == 0; }

static int resolve(const char *cmd, char *out) {
  char cand[PATH_MAX];
  if (strchr(cmd, '/')) return realpath(cmd, out) != NULL;
  const char *path = getenv("PATH");
  if (!path) return 0;
  size_t clen = strlen(cmd);
  for (const char *s = path; *s;) {
    const char *e = strchr(s, ':');
    size_t n = e ? (size_t)(e - s) : strlen(s);
    if (n + clen + 2 < sizeof(cand)) {
      memcpy(cand, s, n);
      cand[n] = '/';
      memcpy(cand + n + 1, cmd, clen + 1);
      if (access(cand, X_OK) == 0 && realpath(cand, out)) return 1;
    }
    if (!e) break;
    s = e + 1;
  }
  return 0;
}

static int nix_interpreter(const char *file) {
  int fd = open(file, O_RDONLY | O_CLOEXEC);
  if (fd < 0) return 0;
  int hit = 0;
  Elf64_Ehdr eh;
  Elf64_Phdr ph[64];
  if (pread(fd, &eh, sizeof eh, 0) != sizeof eh || memcmp(eh.e_ident, ELFMAG, SELFMAG) ||
      eh.e_ident[EI_CLASS] != ELFCLASS64 || eh.e_phentsize != sizeof(Elf64_Phdr) || eh.e_phnum > 64)
    goto out;
  size_t len = eh.e_phnum * sizeof(Elf64_Phdr);
  if (pread(fd, ph, len, eh.e_phoff) != (ssize_t)len) goto out;
  for (int i = 0; i < eh.e_phnum; i++) {
    if (ph[i].p_type != PT_INTERP) continue;
    char interp[sizeof(STORE)];
    if (ph[i].p_filesz >= sizeof(STORE) &&
        pread(fd, interp, sizeof(STORE) - 1, ph[i].p_offset) == sizeof(STORE) - 1) {
      interp[sizeof(STORE) - 1] = 0;
      hit = in_store(interp);
    }
    break;
  }
out:
  close(fd);
  return hit;
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: nix-ld-run COMMAND [ARGS...]\n");
    return 2;
  }
  char real[PATH_MAX];
  if (resolve(argv[1], real) && !in_store(real) && nix_interpreter(real)) {
    const char *old = getenv("LD_LIBRARY_PATH");
    if (old && *old) {
      char *v = malloc(sizeof(LIBS) + strlen(old) + 1);
      if (!v) return 1;
      sprintf(v, "%s:%s", LIBS, old);
      setenv("LD_LIBRARY_PATH", v, 1);
    } else {
      setenv("LD_LIBRARY_PATH", LIBS, 1);
    }
  }
  execvp(argv[1], argv + 1);
  perror(argv[1]);
  return 127;
}
