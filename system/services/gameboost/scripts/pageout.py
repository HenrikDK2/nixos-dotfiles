# pageout.py PID...: move each PID's private anonymous memory to swap (zram)
# with process_madvise(MADV_PAGEOUT). Pages the process touches again fault
# back in; pages shared with other processes are left alone by the kernel.
import ctypes
import os
import sys

SYS_pidfd_open, SYS_process_madvise, MADV_PAGEOUT = 434, 440, 21
# The kernel silently cuts one call's total length at ~2 GiB; stay below it.
CHUNK = 1 << 30


class iovec(ctypes.Structure):
    _fields_ = [("base", ctypes.c_void_p), ("len", ctypes.c_size_t)]


libc = ctypes.CDLL(None, use_errno=True)
libc.syscall.restype = ctypes.c_long
# syscall() is variadic and reads every argument as a long.
L = ctypes.c_long


def regions(pid):
    # Private, writable, anonymous: no path, [heap] or a named [anon:...].
    with open(f"/proc/{pid}/maps") as f:
        for line in f:
            fields = line.split(maxsplit=5)
            path = fields[5].strip() if len(fields) > 5 else ""
            perms = fields[1]
            if perms[1] == "w" and perms[3] == "p" and (
                path in ("", "[heap]") or path.startswith("[anon:")
            ):
                start, end = (int(x, 16) for x in fields[0].split("-"))
                yield start, end - start


for arg in sys.argv[1:]:
    try:
        pid = int(arg)
        todo = list(regions(pid))
    except (ValueError, OSError):
        continue
    fd = libc.syscall(L(SYS_pidfd_open), L(pid), L(0))
    if fd < 0:
        continue
    try:
        # One region per call: the kernel stops a call at the first range it
        # rejects (mlocked, or unmapped since maps was read), skipping the rest.
        for start, length in todo:
            for off in range(0, length, CHUNK):
                iov = iovec(start + off, min(CHUNK, length - off))
                libc.syscall(L(SYS_process_madvise), L(fd), ctypes.byref(iov),
                             L(1), L(MADV_PAGEOUT), L(0))
    finally:
        os.close(fd)
