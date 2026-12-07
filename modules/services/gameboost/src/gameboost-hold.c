/* gameboost-hold: hold power-profiles-daemon's "performance" profile until
 * SIGTERM, or until PPD drops the hold.
 *
 * PPD keeps a hold only while the caller stays connected to the system bus,
 * so a one-shot busctl/gdbus call would be released at once, and
 * powerprofilesctl's "launch" mode keeps a Python interpreter (~25 MB)
 * resident for the whole game. This helper sleeps in poll() instead, woken
 * only by a signal or a bus message meant for it.
 *
 * Runs as gameboost-hold.service (Type=notify): it reports READY only once
 * the hold is granted, so `systemctl start` fails when PPD is missing or
 * refuses, and start.sh then falls back to writing sysfs itself. If the
 * process dies, its bus connection closes and PPD drops the hold.
 *
 * PPD cancels every hold when the profile is changed by hand or by
 * powerdevil (its AC switch), and forgets them when it restarts. Then this
 * exits with status 3 (SuccessExitStatus) without holding again, which
 * could fight powerdevil: `systemctl is-active` tells start.sh and
 * gameboost-status that the hold is gone, and StatusText says why.
 */
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/signalfd.h>
#include <systemd/sd-bus.h>
#include <systemd/sd-daemon.h>
#include <time.h>
#include <unistd.h>

#define PPD_NAME "org.freedesktop.UPower.PowerProfiles"
#define PPD_PATH "/org/freedesktop/UPower/PowerProfiles"
#define EXIT_RELEASED 3

static uint32_t cookie;
static int released;

static void active_profile(sd_bus *bus, char *buf, size_t n) {
  char *p = NULL;
  snprintf(buf, n, "unknown");
  if (sd_bus_get_property_string(bus, PPD_NAME, PPD_PATH, PPD_NAME,
                                 "ActiveProfile", NULL, &p) >= 0 && p)
    snprintf(buf, n, "%s", p);
  free(p);
}

/* BUS NULL: PPD left the bus. Asking it for the profile would start it
 * again through D-Bus activation, after someone stopped it. */
static void gone(sd_bus *bus, const char *why) {
  char prof[64] = "unknown";
  if (bus)
    active_profile(bus, prof, sizeof prof);
  printf("Hold released: %s (active profile: %s)\n", why, prof);
  fflush(stdout);
  sd_notifyf(0, "STATUS=released: %s (profile %s)", why, prof);
  released = 1;
}

/* ProfileReleased(u cookie): sent for every released hold. */
static int on_released(sd_bus_message *m, void *data, sd_bus_error *e) {
  uint32_t c;
  (void)e;
  if (sd_bus_message_read(m, "u", &c) >= 0 && c == cookie)
    gone(data, "profile changed");
  return 0;
}

/* PPD left the bus (restart or crash): its holds are gone with it. */
static int on_owner(sd_bus_message *m, void *data, sd_bus_error *e) {
  const char *name, *old, *new;
  (void)e;
  (void)data;
  if (sd_bus_message_read(m, "sss", &name, &old, &new) >= 0 &&
      !strcmp(name, PPD_NAME) && !*new)
    gone(NULL, "power-profiles-daemon stopped");
  return 0;
}

/* PerformanceDegraded: the hold stands, but the CPU is not at full speed
 * (lap detection, high temperature). Shown in StatusText. */
static int on_props(sd_bus_message *m, void *data, sd_bus_error *e) {
  const char *iface, *key, *val;
  (void)data;
  (void)e;
  if (sd_bus_message_read(m, "s", &iface) < 0 || strcmp(iface, PPD_NAME) ||
      sd_bus_message_enter_container(m, 'a', "{sv}") < 0)
    return 0;
  while (sd_bus_message_enter_container(m, 'e', "sv") > 0) {
    if (sd_bus_message_read(m, "s", &key) >= 0 &&
        !strcmp(key, "PerformanceDegraded") &&
        sd_bus_message_read(m, "v", "s", &val) >= 0) {
      printf("Performance degraded: %s\n", *val ? val : "no");
      fflush(stdout);
      sd_notifyf(0, "STATUS=holding performance%s%s", *val ? "; degraded: " : "",
                 val);
    } else {
      sd_bus_message_skip(m, "v");
    }
    sd_bus_message_exit_container(m);
  }
  return 0;
}

int main(int argc, char **argv) {
  const char *reason = argc > 1 ? argv[1] : "Game running";
  sd_bus_error err = SD_BUS_ERROR_NULL;
  sd_bus_message *reply = NULL;
  sd_bus *bus = NULL;
  sigset_t ss;
  int r, sfd;

  /* Block before connecting so an early SIGTERM is not lost. */
  sigemptyset(&ss);
  sigaddset(&ss, SIGTERM);
  sigaddset(&ss, SIGINT);
  sigprocmask(SIG_BLOCK, &ss, NULL);
  sfd = signalfd(-1, &ss, SFD_CLOEXEC | SFD_NONBLOCK);
  if (sfd < 0) {
    fprintf(stderr, "gameboost-hold: signalfd: %s\n", strerror(errno));
    return 1;
  }

  r = sd_bus_open_system(&bus);
  if (r < 0) {
    fprintf(stderr, "gameboost-hold: system bus: %s\n", strerror(-r));
    return 1;
  }
  sd_bus_set_method_call_timeout(bus, 2 * 1000000ULL);

  /* Subscribed before the hold, so a release right after it is seen. */
  if (sd_bus_match_signal(bus, NULL, PPD_NAME, PPD_PATH, PPD_NAME,
                          "ProfileReleased", on_released, bus) < 0 ||
      /* Only PPD's name: not woken by every bus client coming and going. */
      sd_bus_add_match(bus, NULL,
                       "type='signal',sender='org.freedesktop.DBus',"
                       "path='/org/freedesktop/DBus',"
                       "interface='org.freedesktop.DBus',"
                       "member='NameOwnerChanged',arg0='" PPD_NAME "'",
                       on_owner, bus) < 0 ||
      sd_bus_match_signal(bus, NULL, PPD_NAME, PPD_PATH,
                          "org.freedesktop.DBus.Properties",
                          "PropertiesChanged", on_props, bus) < 0)
    fprintf(stderr, "gameboost-hold: cannot watch the hold (continuing)\n");

  r = sd_bus_call_method(bus, PPD_NAME, PPD_PATH, PPD_NAME, "HoldProfile",
                         &err, &reply, "sss", "performance", reason,
                         "gameboost");
  if (r < 0 || sd_bus_message_read(reply, "u", &cookie) < 0) {
    fprintf(stderr, "gameboost-hold: HoldProfile failed: %s\n",
            err.message ? err.message : strerror(-r));
    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);
    sd_bus_flush_close_unref(bus);
    return 1;
  }
  sd_bus_message_unref(reply);

  /* PerformanceDegraded is signalled only when it changes: one already set
   * (lap detection, high temperature) is read once here. */
  char *degraded = NULL;
  sd_bus_get_property_string(bus, PPD_NAME, PPD_PATH, PPD_NAME,
                             "PerformanceDegraded", NULL, &degraded);
  printf("Holding the performance profile (cookie %u)%s%s\n", cookie,
         degraded && *degraded ? "; performance degraded: " : "",
         degraded ? degraded : "");
  fflush(stdout);
  sd_notifyf(0, "READY=1\nSTATUS=holding performance%s%s",
             degraded && *degraded ? "; degraded: " : "",
             degraded ? degraded : "");
  free(degraded);

  for (;;) {
    /* Everything already queued first: poll() only sees new data. */
    while ((r = sd_bus_process(bus, NULL)) > 0 && !released)
      ;
    if (released)
      break;
    if (r < 0) { /* the bus went away: so did the hold */
      fprintf(stderr, "gameboost-hold: bus: %s\n", strerror(-r));
      sd_notify(0, "STATUS=released: bus connection lost");
      sd_bus_flush_close_unref(bus);
      return EXIT_RELEASED;
    }

    struct pollfd p[2] = {{sfd, POLLIN, 0},
                          {sd_bus_get_fd(bus), (short)sd_bus_get_events(bus), 0}};
    uint64_t usec;
    int timeout = -1;
    if (sd_bus_get_timeout(bus, &usec) >= 0 && usec != UINT64_MAX) {
      struct timespec t;
      clock_gettime(CLOCK_MONOTONIC, &t);
      uint64_t now = (uint64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
      timeout = usec <= now ? 0 : (int)((usec - now + 999) / 1000);
    }
    if (poll(p, 2, timeout) < 0 && errno != EINTR)
      break;
    if (p[0].revents & POLLIN)
      break; /* SIGTERM/SIGINT */
  }

  if (released) {
    sd_bus_flush_close_unref(bus);
    return EXIT_RELEASED;
  }
  /* PPD may already have dropped the hold; an error here is expected then. */
  sd_bus_call_method(bus, PPD_NAME, PPD_PATH, PPD_NAME, "ReleaseProfile",
                     NULL, NULL, "u", cookie);
  sd_bus_flush_close_unref(bus);
  return 0;
}
