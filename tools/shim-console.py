#!/usr/bin/env python3
"""
Talk to the vivo Y21L shim's CDC-ACM console.

The shim takes over only the ChipIdea core and leaves LK/XBL's PHY setup
alone, so the host sees /dev/cu.usbmodem* about a second after the shim
starts. Two host -> device commands are available:

  D   replay the whole ramoops ring (everything the shim printed, including
      the lines emitted before the host opened the port)
  R   drop PS_HOLD, which reboots the phone into fastboot for the next flash

Usage:
  python3 tools/shim-console.py            # stream until Ctrl-C
  python3 tools/shim-console.py D          # dump the log and exit
  python3 tools/shim-console.py R          # reboot to fastboot
  python3 tools/shim-console.py D -o out/shim.log
"""

import argparse
import glob
import os
import select
import sys
import termios
import time

BAUD = termios.B115200


def find_port(timeout=30.0):
    """Wait for the gadget to appear, newest match first."""
    end = time.time() + timeout
    while time.time() < end:
        ports = sorted(glob.glob("/dev/cu.usbmodem*"))
        if ports:
            return ports[0]
        time.sleep(0.25)
    return None


def open_port(path):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
    attrs = termios.tcgetattr(fd)
    attrs[3] &= ~(termios.ECHO | termios.ICANON | termios.ISIG)
    attrs[4] = attrs[5] = BAUD
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    return fd


def read_until(fd, marker, timeout):
    buf = b""
    end = time.time() + timeout
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.25)
        if not r:
            continue
        try:
            chunk = os.read(fd, 8192)
        except OSError:
            break
        if not chunk:
            break
        buf += chunk
        if marker and marker in buf:
            break
    return buf


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("command", nargs="?", default="",
                    help="D = dump the ramoops log, R = reboot to fastboot")
    ap.add_argument("-o", "--output", help="write captured bytes here")
    ap.add_argument("-t", "--timeout", type=float, default=20.0)
    ap.add_argument("-w", "--wait", type=float, default=30.0,
                    help="seconds to wait for the port to appear")
    args = ap.parse_args()

    port = find_port(args.wait)
    if not port:
        sys.exit("no /dev/cu.usbmodem* found -- is the shim running?")

    fd = open_port(port)
    # macOS only asserts DTR when the port is opened; give the gadget a moment.
    time.sleep(0.4)

    # Drain whatever is already in flight (the 1 Hz heartbeat) so the capture
    # starts at the reply to our command rather than mid-stream.
    read_until(fd, None, 0.6)

    cmd = args.command.strip()[:1].upper()
    if cmd:
        # The gadget only re-arms its OUT endpoint after a completion, so a
        # single byte is often NAKed and lost. Repeat until it sticks.
        for _ in range(6):
            os.write(fd, cmd.encode())
            time.sleep(0.2)

    marker = b"END SHIM LOG" if cmd == "D" else None
    data = read_until(fd, marker, args.timeout)
    os.close(fd)

    if args.output:
        with open(args.output, "wb") as fh:
            fh.write(data)
        print("wrote %d bytes to %s" % (len(data), args.output))
    else:
        sys.stdout.write(data.decode("ascii", "replace"))


if __name__ == "__main__":
    main()
