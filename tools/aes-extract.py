#!/usr/bin/env python3
"""Extract the AES primitives from osfmk/arm64/sleh.c for host testing.

tools/aes-test.c includes the result, so the host test exercises the exact
code the kernel runs instead of a copy that can drift.

Writes /tmp/aes-prims.h by default; pass a path to override.

Usage: python3 tools/aes-extract.py [outfile]
"""
import os
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(REPO, "xnu", "osfmk", "arm64", "sleh.c")
OUT = sys.argv[1] if len(sys.argv) > 1 else "/tmp/aes-prims.h"

text = open(SRC).read()

start = text.index("static const uint8_t op2_aes_sbox[256] = {")

# Everything up to the round helper: sbox tables, xtime, SubBytes, ShiftRows,
# MixColumns, InvMixColumns. The round helper itself is reproduced in the
# harness so the test can be read without the kernel around it.
marker = "/*\n * One AESE or AESD."
end = text.index(marker)

body = text[start:end]
open(OUT, "w").write(
    "/* EXTRACTED FROM osfmk/arm64/sleh.c by tools/aes-extract.py\n"
    " * Do not edit; regenerate instead. */\n"
    "#include <stdint.h>\n"
    "typedef int boolean_t;\n"
    "#define FALSE 0\n"
    "#define TRUE 1\n\n" + body)
print(f"wrote {OUT} ({len(body)} bytes from {os.path.relpath(SRC, REPO)})")
