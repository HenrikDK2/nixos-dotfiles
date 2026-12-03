{ ... }:

# Static sysctls, applied by systemd-sysctl early in boot (and to network
# interfaces as they appear) instead of by a script after NetworkManager.
# NixOS sets its own values for some of these keys with mkDefault, so plain
# definitions win; rmem_max/wmem_max take the highest value any module sets.
#
# Left at the kernel/NixOS values on purpose:
# - kernel.watchdog, kernel.nmi_watchdog: already off on the kernel command line.
# - fs.inotify.max_user_watches: NixOS already sets 524288.
# - fs.file-max: systemd raises it further at boot; a value here would lower it.
# - kernel.timer_migration: only affects hrtimers since kernel 6.9.
# - KSM: off by default (hardware.ksm is not enabled).
{
  boot.kernel.sysctl = {
    # ---------- Memory ----------
    "vm.compaction_proactiveness" = 0;    # no background compaction CPU spikes
    "vm.max_map_count" = 2147483642;      # games and large apps map a lot
    "vm.zone_reclaim_mode" = 0;           # never reclaim instead of using a remote NUMA node
    "vm.page_lock_unfairness" = 1;
    "vm.page-cluster" = 0;                # zram: swap in single pages, no readahead
    "vm.dirty_ratio" = 10;                # flush earlier, so writeback never stalls for long
    "vm.dirty_background_ratio" = 5;
    "vm.dirty_writeback_centisecs" = 1500;
    "vm.vfs_cache_pressure" = 50;         # keep dentries and inodes cached longer
    "vm.stat_interval" = 5;               # less CPU on memory bookkeeping
    # With zram: no reclaim bursts after fragmentation events.
    "vm.watermark_boost_factor" = 0;

    # ---------- CPU and scheduler ----------
    "kernel.sched_autogroup_enabled" = 0; # no per-session grouping skewing single-threaded games
    "kernel.perf_event_paranoid" = 2;
    "kernel.hung_task_timeout_secs" = 0;  # no hung-task scans
    "kernel.numa_balancing" = 0;          # no NUMA page scanning

    # ---------- Network ----------
    "net.ipv4.tcp_fastopen" = 3;          # data in the first SYN, client and server
    "net.ipv4.tcp_slow_start_after_idle" = 0;
    "net.ipv4.tcp_mtu_probing" = 1;       # find the path MTU instead of fragmenting
    "net.core.rmem_max" = 16777216;       # bigger socket buffers for fast downloads
    "net.core.wmem_max" = 16777216;
    "net.ipv4.tcp_rmem" = "4096 87380 16777216";
    "net.ipv4.tcp_wmem" = "4096 87380 16777216";
    "net.core.netdev_budget" = 600;       # more packets per softirq run
    "net.ipv4.tcp_no_metrics_save" = 1;   # no per-destination TCP metrics cache

    # ---------- Kernel hardening ----------
    "kernel.dmesg_restrict" = 1;
    "kernel.kptr_restrict" = 2;           # hide kernel pointers from everyone
    "kernel.unprivileged_bpf_disabled" = 1;
    "kernel.kexec_load_disabled" = 1;
    "kernel.sysrq" = 0;
    "fs.suid_dumpable" = 0;
    "kernel.core_pattern" = "|/dev/null"; # drop core dumps, they can hold secrets

    # ---------- Network hardening ----------
    "net.ipv4.tcp_syncookies" = 1;
    "net.ipv4.tcp_timestamps" = 0;        # less to fingerprint
    "net.ipv4.tcp_rfc1337" = 1;           # no TIME_WAIT assassination
    "net.ipv4.tcp_dsack" = 0;
    # Drop spoofed source addresses. Strict on paper, but systemd's
    # 50-default.conf sets 2 (loose) on each interface and the kernel uses the
    # higher value, so the effective mode is loose.
    "net.ipv4.conf.all.rp_filter" = 1;
    "net.ipv4.conf.default.rp_filter" = 1;
    # No ICMP redirects or source routing: nothing may reroute traffic.
    "net.ipv4.conf.all.send_redirects" = 0;
    "net.ipv4.conf.all.accept_redirects" = 0;
    "net.ipv4.conf.default.accept_redirects" = 0;
    "net.ipv4.conf.all.secure_redirects" = 0;
    "net.ipv4.conf.default.secure_redirects" = 0;
    "net.ipv6.conf.all.accept_redirects" = 0;
    "net.ipv6.conf.default.accept_redirects" = 0;
    "net.ipv4.conf.all.accept_source_route" = 0;
    "net.ipv4.conf.default.accept_source_route" = 0;
    "net.ipv6.conf.all.accept_source_route" = 0;
    "net.ipv6.conf.default.accept_source_route" = 0;
    "net.ipv6.conf.all.accept_ra" = 0;    # no rogue router advertisements
    "net.ipv6.conf.default.accept_ra" = 0;
    "net.ipv4.icmp_echo_ignore_all" = 1;  # don't answer pings
    "net.ipv6.icmp.echo_ignore_all" = 1;
    "net.ipv4.icmp_echo_ignore_broadcasts" = 1;
    "net.ipv4.icmp_ignore_bogus_error_responses" = 1;
    # IPv6 is unused. NetworkManager turns it back on per device for any
    # connection whose ipv6.method isn't "disabled" (the default is "auto"),
    # and handles router advertisements itself, so accept_ra above doesn't
    # stop that either. networking.enableIPv6 = false only sets these same
    # two sysctls; to keep IPv6 off, set ipv6.method=disabled on the
    # connection (nmcli connection modify <name> ipv6.method disabled).
    "net.ipv6.conf.all.disable_ipv6" = 1;
    "net.ipv6.conf.default.disable_ipv6" = 1;

    # Turning off SACK and window scaling would cut fingerprinting further,
    # but slows downloads (Arma Reforger Workshop, possibly others).
    # "net.ipv4.tcp_sack" = 0;
    # "net.ipv4.tcp_window_scaling" = 0;
  };
}
