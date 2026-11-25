#!/usr/bin/env python3
"""Single-open capture for a LIVE boot-1 run.

Why this is not m2-capture.py
-----------------------------

m2-capture.py exists for the two-boot cycle: it reopens the CDC-ACM port after
every disconnect and gives up on a session after 90 s of silence. Both of those
are wrong once XNU streams the log itself:

  * Reopening is not free any more. macOS issues class requests
    (SET_CONTROL_LINE_STATE and friends) when a tty is opened, and after the
    shim hands off there is nothing servicing EP0 -- XNU's live console is
    TX-only by design. A reopen after handoff therefore hangs the host in
    open() rather than producing a log.

  * 90 s of silence is normal. A boot can sit in a long eMMC read with the
    console quiet, and the whole point of a live run is to see what happens
    after that.

So: open the port exactly once, hold it, and read until the window ends or the
device disappears (which is what the op2_maxboot reset looks like).

The port must be opened while the SHIM still owns EP0, i.e. before handoff.
tools/live.sh starts this before the flash for exactly that reason.

Usage: python3 tools/live-capture.py [seconds] [outfile]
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
    duration = float(sys.argv[1]) if len(sys.argv) > 1 else 360.0
    out_path = sys.argv[2] if len(sys.argv) > 2 else "out/live.log"
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    open(out_path, "wb").close()

    end = time.time() + duration
    with open(out_path, "ab", buffering=0) as out:
        # Wait for the gadget to enumerate. The shim only waits ~6 s for the
        # host to configure it, so this has to be polled tightly.
        dev = None
        while time.time() < end:
            found = ports()
            if found:
                dev = found[0]
                break
            time.sleep(0.05)
        if dev is None:
            print("[live] no port appeared in %.0fs" % duration, flush=True)
            return 2

        fd = open_port(dev)
        if fd is None:
            print("[live] %s appeared but would not open" % dev, flush=True)
            return 2

        print("[live] opened %s at %s" % (dev, time.strftime("%H:%M:%S")),
              flush=True)
        out.write(("##### LIVE %s @ %s #####\n"
                   % (dev, time.strftime("%H:%M:%S"))).encode())

        total = 0
        last = time.time()
        silent_logged = False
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
                        total += len(chunk)
                        last = time.time()
                        silent_logged = False
                        continue
                if not os.path.exists(dev):
                    print("[live] %s went away after %.0fs -- device reset"
                          % (dev, time.time() - (end - duration)), flush=True)
                    break
                # Silence is not failure. Say so once, then keep the fd open:
                # reopening would hang on an unserviced EP0.
                if not silent_logged and time.time() - last > 120:
                    print("[live] silent for 120s, still holding the port",
                          flush=True)
                    silent_logged = True
        finally:
            try:
                os.close(fd)
            except OSError:
                pass

        print("[live] done, %d bytes -> %s" % (total, out_path), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
