#!/usr/bin/env python3
"""Wrap a raw arm64 binary in a minimal Mach-O that mkpayload.py accepts.

The fake kernel has one __TEXT segment and an LC_UNIXTHREAD entry pointing at
_start, so the Vivo shim relocates it and jumps exactly as it would for XNU.
"""
import struct
import sys

LC_SEGMENT_64 = 0x19
LC_UNIXTHREAD = 0x5
CPU_TYPE_ARM64 = 0x0100000c
MH_EXECUTE = 2
ARM_THREAD_STATE64 = 6
VMADDR = 0xfffffff007000000
PAGE = 0x1000

# Mach-O header + segment command + thread command.
HDR_SIZE = 32
SEG_SIZE = 72
THREAD_STATE_SIZE = 32 * 8 + 8 + 4   # x0..x31, pc, cpsr
THREAD_CMD_SIZE = 8 + 8 + THREAD_STATE_SIZE
CODE_OFF = HDR_SIZE + SEG_SIZE + THREAD_CMD_SIZE


def main():
    src, out = sys.argv[1], sys.argv[2]
    code = open(src, "rb").read()
    # A real Mach-O maps the header and load commands as part of __TEXT, so
    # fileoff is 0 and the entry points at the code inside the segment.
    text_size = CODE_OFF + len(code)
    vmsize = (text_size + PAGE - 1) & ~(PAGE - 1)
    entry = VMADDR + CODE_OFF

    seg = struct.pack(
        "<II16sQQQQiiII",
        LC_SEGMENT_64, SEG_SIZE, b"__TEXT",
        VMADDR, vmsize, 0, text_size,
        7, 7, 0, 0,
    )
    assert len(seg) == SEG_SIZE

    thread = struct.pack("<II", LC_UNIXTHREAD, THREAD_CMD_SIZE)
    thread += struct.pack("<II", ARM_THREAD_STATE64, 33)
    thread += b"\0" * (32 * 8) + struct.pack("<Q", entry) + struct.pack("<I", 0)
    assert len(thread) == THREAD_CMD_SIZE, (len(thread), THREAD_CMD_SIZE)

    hdr = struct.pack("<8I", 0xfeedfacf, CPU_TYPE_ARM64, 0, MH_EXECUTE,
                      2, len(seg) + len(thread), 0, 0)
    assert len(hdr) == HDR_SIZE
    with open(out, "wb") as f:
        f.write(hdr + seg + thread + code)
    print(f"{out}: {len(hdr + seg + thread + code)} bytes, "
          f"entry {entry:#x}, code at {CODE_OFF:#x}")


if __name__ == "__main__":
    main()
