#!/usr/bin/env python3
"""
b633-fixtures.py -- build one synthetic log per VERDICT the b633 runner can
emit, so `verdict-exclusive.sh --cover` can prove two properties at once:

  EXCLUSIVITY  every log yields exactly one `VERDICT:` line
  COVERAGE     every token is reachable, i.e. no branch is dead code

Why a generator and not hand-written files: b632's fixtures were built ad hoc
in /tmp and two of them silently did not change when the marker text was
edited, because an earlier replacement had already rewritten the string the
second one searched for. One generator with one template cannot do that.

Usage:
    tools/b633-fixtures.py OUTDIR        # writes OUTDIR/*.log, prints the list

The templates reproduce the log's real shape: two band submissions per rep
(1242x512 for layer A, 1242x256 for layer B, issued second and covering the
top rows), each preceded by its own prediction line, followed by eight row
lines at 0,64,...,448.
"""

import os
import sys

MARK = ("OP2 GPU8916 F4b-2b: b633 M6.2b PITCHSEP -- page C is 64x4 at "
        "pitch 5120 with PITCHALIGN 0")

DESC = ("OP2 GPU8916 F4b-2b: b633 DESCRIPTOR page C 0x%08x %ux%u RGBA8 "
        "pitch %u, PITCHALIGN %u; CONST0 0x%08x CONST1 0x%08x CONST2 "
        "0x%08x INDX 14 -> mip[0] 0x%08x. uv 0.15/0.55/0.85 -> texel "
        "(9,0)/(35,2)/(54,3). stride 5120 (PITCH) -> "
        "0xff800009/0xff800223/0xff800336; stride 256 (4xWIDTH) -> "
        "0xff800009/0xff8100a3/0xff8100f6; stride 64 -> "
        "0xff800009/0xff810043/0xff810066; stride 4096 (PITCHALIGN 8) -> "
        "0xff800009/0xff810823/0xff810c36")

# probe -> (uv bits, texel x, texel y, dword under stride 5120)
PROBES = {
    1: ("0x3e19999a", 9, 0, "0xff800009"),
    2: ("0x3f0ccccd", 35, 2, "0xff800223"),
    3: ("0x3f59999a", 54, 3, "0xff800336"),
}

PROG_OK = "0x00000000 0x20244004"     # kIr3SamTex: mov r1.x, c0.x
PROG_VAR = "0x02c00040 0xc7c20000"    # kIr3FsVarCol: ldlv r0.xy, l[32]


def band(h, probe, dword, prog=PROG_OK):
    uv, tx, ty, _ = PROBES[probe]
    return (f"OP2 GPU8916 F4b-2b: b633 BAND 1242x{h} probe {probe} uv {uv} "
            f"prog ca_uber_fragment_lp0_cp0_fo1 op {prog} -- one texel of "
            f"page C; predict texel ({tx},{ty}) -> {dword}")


def row(r, dword):
    return (f"OP2 FB: b590 row {r} x 0..1241 ours 0 zero 0 other 1242 "
            f"sent 0 left {dword} mid {dword} right {dword}")


def sentinel_row(r):
    return f"OP2 FB: b590 row {r} all sentinel"


def rep(probe_a, dword_a, probe_b, dword_b, rows=True):
    """One rep: layer A (512) then layer B (256), then the readback."""
    out = [band(512, probe_a, dword_a), band(256, probe_b, dword_b)]
    if rows:
        for r in (0, 64, 128, 192):
            out.append(row(r, dword_b))          # r < 256 -> layer B
        for r in (256, 320, 384, 448):
            out.append(row(r, dword_a))          # r >= 256 -> layer A
    return out


def boot(lines, mark=True, desc=True, panic=False):
    out = []
    if mark:
        out.append(MARK)
    out.append("OP2 GPU8916 F4b-2b: b631 VPC-ORDER -- the varying state is "
               "emitted AFTER PC_PRIM_VTX_CNTL")
    out.append("OP2 GPU8916 F4b-2b: b623 band 1242x512 var 0 -- the varying "
               "is written to the colour")
    if desc:
        out.append(DESC)
    # `lines` may be a flat list of strings or a list of rep() lists; flatten
    # one level so a caller can pass either without thinking about it.
    for item in lines:
        if isinstance(item, list):
            out.extend(item)
        else:
            out.append(item)
    if panic:
        out.append("OP2 PANIC: something gave up")
    return "\n".join(out) + "\n"


# A correct boot: three reps cycling the probes, each pair (A,B) with its own
# prediction and its own rows. Probe 1's dword is (9,0).
OK_REPS = [
    rep(1, "0xff800009", 2, "0xff800223"),
    rep(3, "0xff800336", 1, "0xff800009"),
    rep(2, "0xff800223", 3, "0xff800336"),
]

CASES = {}

# --- the three successful reads -------------------------------------------
CASES["pitch_5120"] = boot(OK_REPS)

CASES["width4"] = boot([
    rep(1, "0xff800009", 2, "0xff8100a3"),
    rep(3, "0xff8100f6", 1, "0xff800009"),
])

CASES["pitchalign4096"] = boot([
    rep(1, "0xff800009", 2, "0xff810823"),
    rep(3, "0xff810c36", 1, "0xff800009"),
])

CASES["stride64"] = boot([
    rep(1, "0xff800009", 2, "0xff810043"),
    rep(3, "0xff810066", 1, "0xff800009"),
])

# --- a real dword that is none of the four families ------------------------
CASES["unknown_family"] = boot([
    rep(1, "0xff800009", 2, "0xff810007"),
    rep(3, "0xff810008", 1, "0xff800009"),
])

# --- refusals and structural failures -------------------------------------
# The phone did not enumerate, so the capture is empty. This must NOT read as
# wrong_image: nothing was read, so nothing is claimed about the image.
CASES["no_capture"] = ""

CASES["wrong_image"] = boot(OK_REPS, mark=False)

CASES["panicked"] = boot(OK_REPS, panic=True)

CASES["still_declaring"] = boot(
    OK_REPS + ["OP2 GPU8916 F4b-2b: b623 band 1242x512 var 1 -- the varying "
               "is declared"])

CASES["wrong_program"] = boot([
    rep(1, "0xff800009", 2, "0xff800223"),
] + [band(512, 1, "0xff800009", prog=PROG_VAR)])

CASES["no_descriptor"] = boot(OK_REPS, desc=False)

CASES["no_band"] = boot([])

CASES["no_band_colour"] = boot([
    band(512, 1, "0xff800009"), band(256, 2, "0xff800223"),
    sentinel_row(0), sentinel_row(64), sentinel_row(256),
])

CASES["no_marker"] = boot([
    band(512, 1, "0xffffffff"), band(256, 2, "0x00000000"),
    row(0, "0x00000000"), row(64, "0xffffffff"),
    row(256, "0x8000ff00"), row(320, "0xffffffff"),
])

# Only ONE band line, so no height pair exists and nothing can be attributed.
CASES["unattributable"] = boot([
    band(512, 1, "0xff800009"),
    row(0, "0xff800009"), row(64, "0xff800009"),
    row(256, "0xff800009"), row(320, "0xff800009"),
])

# The right three dwords, attributed to the WRONG probes -- the per-arm latch's
# signature, and the case b632's set match would have PASSED.
#
# This fixture is built to make that difference visible: every rep swaps its two
# layers' dwords, so across the three reps the observed SET is exactly
# {0xff800009, 0xff800223, 0xff800336} -- b632's criterion would match it and
# report descriptor_ok -- while not one row matches its own probe. The
# attribution is the whole reason this runner exists.
def swapped_rep(probe_a, dword_a, probe_b, dword_b):
    out = [band(512, probe_a, dword_a), band(256, probe_b, dword_b)]
    for r in (0, 64, 128, 192):
        out.append(row(r, dword_a))          # layer B shows layer A's dword
    for r in (256, 320, 384, 448):
        out.append(row(r, dword_b))          # layer A shows layer B's dword
    return out


CASES["mixed"] = boot([
    swapped_rep(1, "0xff800009", 2, "0xff800223"),
    swapped_rep(3, "0xff800336", 1, "0xff800009"),
    swapped_rep(2, "0xff800223", 3, "0xff800336"),
])

# Probe 1 is the stride-independent control and must be 0xff800009.
CASES["control_failed"] = boot([
    rep(1, "0xff800111", 2, "0xff800223"),
    rep(3, "0xff800336", 1, "0xff800111"),
])


def main():
    if len(sys.argv) != 2:
        print(__doc__.strip().splitlines()[0])
        print("usage: b633-fixtures.py OUTDIR")
        return 2
    outdir = sys.argv[1]
    os.makedirs(outdir, exist_ok=True)
    for name, text in sorted(CASES.items()):
        path = os.path.join(outdir, f"{name}.log")
        with open(path, "w") as fh:
            fh.write(text)
        print(path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
