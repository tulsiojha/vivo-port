#!/usr/bin/env python3
"""Long-running capture for the vivo Y21L shim console.

Unlike capture-ramoops.py (which keys on unique device nodes), this keeps
reopening the CDC-ACM port for a fixed wall-clock window and appends
everything it sees, marking each reconnect. That is what an M2 run needs:
the shim dumps the previous boot's XNU log, hands control to XNU, the
hardware watchdog bites ~35 s later, and the whole cycle repeats on the
same /dev/cu.usbmodem node.

Usage: python3 tools/m2-capture.py [seconds] [outfile]
"""
import glob
import os
import select
import sys
import termios
import time

PORT_GLOBS = ("/dev/cu.usbmodem*", "/dev/cu.usbserial*")


def ports():
    found = []
    for pat in PORT_GLOBS:
        found.extend(glob.glob(pat))
    return sorted(set(found))


def open_port(dev):
    try:
        fd = os.open(dev, os.O_RDWR | os.O_NONBLOCK | os.O_NOCTTY)
    except OSError:
        return None
    try:
        a = termios.tcgetattr(fd)
        a[1] = 0
        a[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
        a[3] = 0
        a[6][termios.VMIN] = 0
        a[6][termios.VTIME] = 0
        termios.tcsetattr(fd, termios.TCSANOW, a)
    except termios.error:
        pass
    return fd


def main():
    duration = float(sys.argv[1]) if len(sys.argv) > 1 else 240.0
    out_path = sys.argv[2] if len(sys.argv) > 2 else "out/m2-capture.log"
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    open(out_path, "wb").close()

    end = time.time() + duration
    sessions = 0
    with open(out_path, "ab", buffering=0) as out:
        while time.time() < end:
            dev = None
            for p in ports():
                dev = p
                break
            if dev is None:
                time.sleep(0.2)
                continue
            fd = open_port(dev)
            if fd is None:
                time.sleep(0.2)
                continue
            # b622 -- THE NODE THIS FD REFERS TO, recorded at open. When the
            # phone re-enumerates, the path comes back under the SAME NAME but
            # it is a different device node, and the old fd then returns b""
            # forever while os.path.exists() stays true. That is exactly how
            # b620's 240 s capture came back as 58 bytes from a phone that was
            # alive and emitting 60 kB in 40 s. st_rdev identifies the node, so
            # a change means reopen -- not "the console went silent".
            try:
                my_rdev = os.fstat(fd).st_rdev
            except OSError:
                my_rdev = None
            sessions += 1
            out.write(("\n\n##### SESSION %d %s @ %s #####\n"
                       % (sessions, dev, time.strftime("%H:%M:%S"))).encode())
            print("[m2] session %d on %s" % (sessions, dev), flush=True)
            got = 0
            last = time.time()
            last_dev_check = time.time()
            stalled = False
            try:
                while time.time() < end:
                    r, _, _ = select.select([fd], [], [], 0.5)
                    if r:
                        try:
                            chunk = os.read(fd, 65536)
                        except OSError:
                            chunk = b""
                        if chunk:
                            out.write(chunk)
                            got += len(chunk)
                            last = time.time()
                            continue
                    if not os.path.exists(dev):
                        out.write(b"\n##### SILENCE: the port went away #####\n")
                        break
                    # The path exists, but is it still THIS node? See the
                    # st_rdev note at open. Checked at most twice a second.
                    if my_rdev is not None:
                        now = time.time()
                        if now - last_dev_check >= 0.5:
                            last_dev_check = now
                            try:
                                cur = os.stat(dev).st_rdev
                            except OSError:
                                cur = None
                            if cur is not None and cur != my_rdev:
                                out.write(b"\n##### SILENCE: the node was "
                                          b"REPLACED (st_rdev changed) -- "
                                          b"reopening #####\n")
                                break
                    # Port still present but silent for a long time: XNU is
                    # running (or wedged) and the watchdog is pending. Keep
                    # waiting; a reset will make the read fail.
                    #
                    # b592 -- DO NOT GIVE UP ON 90 s OF SILENCE. This used to
                    # `break`, and b591 paid for it: the console stopped
                    # between `OP2CPU(1): ACC map begi` and `ACC map ok`, the
                    # tool closed the port at 7,935 bytes, and a probe of the
                    # SAME phone 4 minutes later read `timer tick: 126000` --
                    # the kernel had been alive the whole time. A stalled
                    # console that resumes on the SAME fd and a reset are not
                    # the same event, and `os.path.exists` is what tells them
                    # apart. So a long silence is MARKED and the read
                    # continues; the session ends only when the port does, or
                    # when the window closes.
                    if got and time.time() - last > 90 and not stalled:
                        stalled = True
                        out.write(b"\n##### SILENCE > 90 s: the port is still "
                                  b"here, so this is a stalled console and "
                                  b"NOT a reset -- still reading #####\n")

            finally:
                try:
                    os.close(fd)
                except OSError:
                    pass
            print("[m2] session %d ended, %d bytes" % (sessions, got), flush=True)
            time.sleep(0.5)
    print("[m2] done, %d session(s) -> %s" % (sessions, out_path), flush=True)


if __name__ == "__main__":
    main()
