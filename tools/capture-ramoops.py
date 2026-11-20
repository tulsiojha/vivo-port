#!/usr/bin/env python3
"""Capture the vivo Y21L shim's previous-ramoops serial dump.

The shim presents a CDC-ACM port (VID 0x5656, PID 0x8916) at 115200 8N1,
emits the persistent kernel log from the previous boot, then continues
booting. A watchdog reset makes it re-enumerate, so this keeps listening
for several sessions and appends them to one log.

The port is opened read/write on purpose: macOS only asserts DTR on open,
and AppleUSBCDCACMData will not start the data pipes without it, so a
read-only open can look like a device that never sends anything.

Usage: python3 tools/capture-ramoops.py [out/ramoops-dump.log]
"""
import glob
import os
import select
import subprocess
import sys
import termios
import time

PORT_GLOBS = ("/dev/cu.usbmodem*", "/dev/cu.usbserial*")
VID_PID = (0x5656, 0x8916)
SESSIONS = 4
OPEN_RETRY_S = 5.0        # the node can appear before the driver is ready
SESSION_QUIET_S = 12.0    # stop a session after this much silence
SESSION_MAX_S = 180.0
TOTAL_MAX_S = 600.0
NO_PORT_WARN_S = 30.0

END_MARKER = b"===== END PREVIOUS RAMOOPS ====="


def ports():
    found = []
    for pat in PORT_GLOBS:
        found.extend(glob.glob(pat))
    return sorted(set(found))


def usb_visible():
    """True if the vivo gadget is on the bus at all (enumeration got that far)."""
    try:
        out = subprocess.run(["system_profiler", "SPUSBDataType"],
                             capture_output=True, text=True, timeout=20).stdout
    except Exception:
        return None
    low = out.lower()
    return "0x5656" in low or ("5656" in low and "8916" in low)


def configure(fd):
    attrs = termios.tcgetattr(fd)
    attrs[1] = 0                                   # cflag: 8N1, no flow ctl
    attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[3] = 0
    attrs[6][termios.VMIN] = 0
    attrs[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attrs)


def open_port(dev):
    deadline = time.time() + OPEN_RETRY_S
    while time.time() < deadline:
        try:
            fd = os.open(dev, os.O_RDWR | os.O_NONBLOCK | os.O_NOCTTY)
        except OSError:
            time.sleep(0.2)
            continue
        try:
            configure(fd)
        except termios.error:
            pass
        return fd
    return None


def capture(dev, out):
    fd = open_port(dev)
    if fd is None:
        print(f"[capture] {dev}: could not open", flush=True)
        return 0

    start = time.time()
    last = start
    total = 0
    tail = b""
    try:
        while True:
            now = time.time()
            if now - start > SESSION_MAX_S:
                break
            r, _, _ = select.select([fd], [], [], 0.5)
            if r:
                try:
                    chunk = os.read(fd, 65536)
                except OSError:
                    chunk = b""
                if chunk:
                    out.write(chunk)
                    out.flush()
                    total += len(chunk)
                    last = time.time()
                    tail = (tail + chunk)[-128:]
                    if END_MARKER in tail:
                        break
                    continue
            if not os.path.exists(dev):
                break
            if total and time.time() - last > SESSION_QUIET_S:
                break
    finally:
        try:
            os.close(fd)
        except OSError:
            pass
    return total


def main():
    log_path = sys.argv[1] if len(sys.argv) > 1 else "out/ramoops-dump.log"
    os.makedirs(os.path.dirname(log_path) or ".", exist_ok=True)

    print(f"[capture] waiting for a vivo CDC-ACM port (logging to {log_path})",
          flush=True)
    start = time.time()
    seen = set()
    sessions = 0
    warned = False

    with open(log_path, "ab", buffering=0) as out:
        while sessions < SESSIONS and time.time() - start < TOTAL_MAX_S:
            fresh = [p for p in ports() if p not in seen]
            if not fresh:
                if not warned and time.time() - start > NO_PORT_WARN_S:
                    warned = True
                    vis = usb_visible()
                    if vis:
                        print("[capture] gadget IS on the bus but macOS created "
                              "no cu.* node -> CDC interface/driver problem",
                              flush=True)
                    else:
                        print("[capture] gadget never enumerated (no 5656:8916 "
                              "on the USB bus) -> PHY/controller bring-up",
                              flush=True)
                time.sleep(0.1)
                continue
            dev = fresh[0]
            seen.add(dev)
            stamp = time.strftime("%H:%M:%S")
            out.write(f"\n\n##### SESSION {sessions + 1} {dev} @ {stamp} #####\n"
                      .encode())
            print(f"[capture] {dev}", flush=True)
            n = capture(dev, out)
            print(f"[capture] {dev}: {n} bytes", flush=True)
            sessions += 1
            time.sleep(1.0)
            if not os.path.exists(dev):
                seen.discard(dev)

    print(f"[capture] done, {sessions} session(s) -> {log_path}", flush=True)
    if sessions == 0:
        print("[capture] no port ever appeared; see the diagnostic above.",
              flush=True)


if __name__ == "__main__":
    main()
