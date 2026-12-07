/* gameboost-pmqos: hold a CPU wake-up latency limit (PM QoS) until SIGTERM.
 *
 *   gameboost-pmqos MAX_US
 *
 * Writing a binary s32 to /dev/cpu_dma_latency tells cpuidle not to use
 * C-states whose exit latency exceeds MAX_US, for as long as that file stays
 * open. The kernel drops the request when the descriptor closes, so it ends
 * with this process however it ends: no state to restore, nothing left
 * behind if it is killed.
 *
 * Runs as gameboost-pmqos.service (Type=notify), started by start.sh and
 * stopped by exit.sh; READY only once the request is in place. Idles in
 * sigwait() in between, without wake-ups.
 */
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <systemd/sd-daemon.h>
#include <unistd.h>

#define PMQOS_DEV "/dev/cpu_dma_latency"

int main(int argc, char **argv) {
  sigset_t ss;
  char *end;
  long us;
  int32_t req;
  int fd, sig;

  if (argc != 2) {
    fprintf(stderr, "usage: gameboost-pmqos MAX_US\n");
    return 2;
  }
  errno = 0;
  us = strtol(argv[1], &end, 10);
  if (errno || end == argv[1] || *end || us < 0 || us > 2000000000L) {
    fprintf(stderr, "gameboost-pmqos: invalid latency: %s\n", argv[1]);
    return 2;
  }
  req = (int32_t)us;

  /* Block before taking the request so an early SIGTERM is not lost. */
  sigemptyset(&ss);
  sigaddset(&ss, SIGTERM);
  sigaddset(&ss, SIGINT);
  sigprocmask(SIG_BLOCK, &ss, NULL);

  fd = open(PMQOS_DEV, O_WRONLY | O_CLOEXEC);
  if (fd < 0) {
    fprintf(stderr, "gameboost-pmqos: %s: %s\n", PMQOS_DEV, strerror(errno));
    return 1;
  }
  if (write(fd, &req, sizeof req) != (ssize_t)sizeof req) {
    fprintf(stderr, "gameboost-pmqos: write %s: %s\n", PMQOS_DEV,
            strerror(errno));
    close(fd);
    return 1;
  }

  printf("Holding CPU wake-up latency at <= %ld us\n", us);
  fflush(stdout);
  sd_notify(0, "READY=1");

  sigwait(&ss, &sig);
  close(fd);
  return 0;
}
