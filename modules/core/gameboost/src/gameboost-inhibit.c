/* gameboost-inhibit: keep the desktop from dimming, locking or suspending
 * for idle until SIGTERM, as the game's user.
 *
 * Runs as gameboost-inhibit@UID.service on that user's session bus, started
 * by start.sh and stopped by exit.sh. Games played with a controller only
 * send no input the desktop sees; SDL games inhibit idle on their own, Wine
 * and many others don't. Asks both interfaces desktops offer:
 *   org.freedesktop.ScreenSaver.Inhibit     screen blanking and locking
 *   org.freedesktop.PowerManagement.Inhibition.Inhibit
 *                                           idle suspend (Plasma)
 * Both drop an inhibition when its caller leaves the bus, so this holds it
 * by staying connected and sleeping until a signal; a crash releases it.
 *
 * Best effort: a session without either interface, or no session bus at
 * all, is reported and the service ends cleanly. READY=1 comes first, before
 * the bus calls (up to 2 s each): the start job never waits for the desktop,
 * so it neither fails nor times out on a slow or busy session.
 */
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <systemd/sd-bus.h>
#include <systemd/sd-daemon.h>

static int inhibit(sd_bus *bus, const char *name, const char *path,
                   const char *iface, const char *what) {
  sd_bus_error err = SD_BUS_ERROR_NULL;
  sd_bus_message *reply = NULL;
  uint32_t cookie;
  int r = sd_bus_call_method(bus, name, path, iface, "Inhibit", &err, &reply,
                             "ss", "GameBoost", "Game running");
  if (r >= 0 && sd_bus_message_read(reply, "u", &cookie) >= 0) {
    printf("Inhibiting %s\n", what);
  } else {
    printf("Cannot inhibit %s: %s\n", what,
           err.message ? err.message : strerror(r < 0 ? -r : EBADMSG));
    r = -1;
  }
  sd_bus_error_free(&err);
  sd_bus_message_unref(reply);
  return r >= 0;
}

int main(void) {
  sd_bus *bus = NULL;
  sigset_t ss;
  int sig, held = 0;

  /* Blocked before connecting, so an early SIGTERM is not lost. */
  sigemptyset(&ss);
  sigaddset(&ss, SIGTERM);
  sigaddset(&ss, SIGINT);
  sigprocmask(SIG_BLOCK, &ss, NULL);
  sd_notify(0, "READY=1\nSTATUS=asking the desktop");

  int r = sd_bus_open_user(&bus);
  if (r < 0) {
    printf("No session bus: %s\n", strerror(-r));
  } else {
    sd_bus_set_method_call_timeout(bus, 2 * 1000000ULL);
    held += inhibit(bus, "org.freedesktop.ScreenSaver",
                    "/org/freedesktop/ScreenSaver",
                    "org.freedesktop.ScreenSaver", "screen saver");
    held += inhibit(bus, "org.freedesktop.PowerManagement.Inhibition",
                    "/org/freedesktop/PowerManagement/Inhibition",
                    "org.freedesktop.PowerManagement.Inhibition",
                    "idle suspend");
  }
  fflush(stdout);
  if (!held) {
    sd_notify(0, "STATUS=nothing to inhibit");
    sd_bus_flush_close_unref(bus);
    return 0;
  }
  sd_notify(0, "STATUS=inhibiting idle");
  /* Nothing to read from the bus: the inhibitions live as long as the
   * connection. */
  while (sigwait(&ss, &sig) == EINTR)
    ;
  sd_bus_flush_close_unref(bus);
  return 0;
}
