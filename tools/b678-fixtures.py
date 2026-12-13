#!/usr/bin/env python3
"""b678-fixtures.py -- prove the b678 harness before spending a boot on it.

    tools/b678-fixtures.py            build the fixtures, run the verdict, report
    tools/b678-fixtures.py --keep     leave out/b678fx-* on disk

WHY THIS EXISTS (b678 section 5). The harness that reads a capture is code, and
in this series the harness has been wrong four times: b676 run 1 attributed a
histogram to the wrong program and reported the answer the author expected,
b673 and b674 each read another program's dword, and b677's expected values came
from a comment that was itself wrong. None of those were hardware faults.

So the harness is now tested against logs whose correct answer is known BEFORE
it runs, and a boot is not allowed until every fixture produces its own verdict
and no two fixtures share one. Two fixtures sharing a verdict means one of the
two outcomes is unreachable -- a check that cannot fail is not a check.

THE FIXTURES ARE SYNTHETIC, AND THAT IS THE POINT. They are not captures; they
are the smallest log that reaches one branch of the harness. A synthetic log can
express "the histogram is missing" or "the marker is duplicated", which a real
capture cannot be asked to produce on demand.

Each fixture is written as out/b678fx-<name>-cycle.log and read by
tools/b678-verdict.sh <name>, i.e. through the same entry point a real capture
uses. Nothing here reaches into the verdict's internals.
"""

import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "out")

CYCLE = ["fo6", "fo7", "fo8", "fo11"]
MARK = {"fo6": 0x40, "fo7": 0x60, "fo8": 0x70, "fo11": 0xA0}
READS = {"fo6": (1, 2, 3), "fo7": (4, 5, 6), "fo8": (7, 8, 9), "fo11": (1, 3, 1)}
SRC1 = {"fo6": (0x04, 0x08, 0x0C), "fo7": (0x10, 0x14, 0x18),
        "fo8": (0x1C, 0x20, 0x24), "fo11": (0x04, 0x0C, 0x04)}

IDENT = ("OP2 GPU8916 F4b-2b: b678 DIAG ATTRIB + SAMEDRAW REF -- fo6/fo7/fo8/"
         "fo11 cycle, markers 0x40/0x60/0x70/0xa0; histogram gated on the "
         "MARKER BYTE not on a draw ordinal; fo11 reads r1,r3,r1 in ONE draw "
         "so B==R tests the regid with no cross-draw value")


def dword(prog, b=0x00, g=0x00, r=0x80):
    return (MARK[prog] << 24) | ((r & 0xFF) << 16) | ((g & 0xFF) << 8) | (b & 0xFF)


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self):
        self.lines = []
        self.seq = 100          # drawInto()'s counter; 2 per band draw
        self.captured = True
        self.ident = IDENT

    def band(self, prog, dw, distinct=1, changed=4096, landed=4, hist=True,
             enc=None, hist_seq=None, band_line=True, samples=None):
        """One band draw: the identity line, the measurement line, the histogram."""
        s0 = self.seq
        s1 = s0 + 2
        self.seq = s1
        rb, rg, rr = enc if enc else READS[prog]
        if band_line:
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b674 BAND 1242x512 prog "
                "ca_uber_fragment_lp0_cp0_%s src1 0x101000%02x 0x101000%02x "
                "0x101000%02x -> B r%d.x G r%d.x R r%d.x -- no texel is "
                "predicted; the registers are decoded from the words above, "
                "not from a comment" % (prog, SRC1[prog][0] & 0xFF,
                                        SRC1[prog][1] & 0xFF,
                                        SRC1[prog][2] & 0xFF, rb, rg, rr))
        self.lines.append(
            "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys 0x95a4b000 "
            "landed %u changed %u/4096 first 0x%08x rows 0..63 cols 0..63 "
            "outside 1 us 41286 lock 1 waited 0 band 1242x512 seq %u..%u "
            "prog ca_uber_fragment_lp0_cp0_%s" % (landed, changed, dw, s0, s1,
                                                  prog))
        if hist:
            hs = s0 + 1 if hist_seq is None else hist_seq
            six = samples if samples else [dw] * 6
            self.lines.append(
                "OP2 GPU8916 F4b: surface histogram: %u distinct in %u changed "
                "dwords -- 0x%08x x%u 0x00000000 x0 0x00000000 x0 0x00000000 "
                "x0 other 0 r0 0x%08x 0x%08x 0x%08x rm 0x%08x 0x%08x 0x%08x "
                "seq %u box 64 stride 1280 tgt 0x95a4b000 mark 1"
                % (distinct, changed if changed else 4096, dw,
                   4096 if changed else 0, six[0], six[1], six[2], six[3],
                   six[4], six[5], hs))
        return self

    def control(self, landed=4):
        # The line the driver prints for a control that RETIRED is
        # `F4b: control: fences 4/4 rbbm ...`; the `control into the driver's
        # own page` line is a different print with a different job. The
        # verdict counts the former, so the fixture must carry the former --
        # this is exactly the class of mistake the fixture set exists to catch.
        if landed == 4:
            self.lines.append(
                "OP2 GPU8916 F4b: control: fences 4/4 rbbm 0x80004001 busy "
                "HI,CP_NRT,GPU rptr 14713 wptr 14713")
            self.lines.append(
                "OP2 GPU8916 F4b: control: tail wait=1 zpass=1 flush=1 have "
                "0x5000056c 0x5000056d 0x5000056b want 0x5000056c 0x5000056d "
                "0x5000056b -- retired -- all three tail packets returned")
        else:
            self.lines.append(
                "OP2 GPU8916 F4b: control: fences %u/4, want 0..0, have "
                "0x00000000 0x00000000 0x00000000 0x00000000 (prefill "
                "0xcdcdcdcd) RPTR=14713 WPTR=14790 start=0 w=96 "
                "fault=0x00000000 int0=0x00000000 me=0x00000000" % landed)
        return self

    def text(self):
        out = []
        if self.ident:
            out.append(self.ident)
        out += self.lines
        if self.captured:
            out.append("=== captured 1048576 bytes ===")
        return "\n".join(out) + "\n"


def full(**over):
    """All four programs measured, each with its own marker. The baseline."""
    log = Log()
    for p in CYCLE:
        log.control()
        dw = over.get(p, dword(p))
        log.band(p, dw)
    return log


FIXTURES = {}

# Two fixtures are allowed to share an outcome when the second one exists to
# prove that a fault does NOT fire. `forge` must reach the same pass as
# `honoured`; what it proves is that fo2's 0x40404040 -- which forges fo6's
# alpha -- is not read as a misattributed subject. Requiring distinctness there
# would force the fixture to assert the opposite of what it is for.
ALLOW_DUP = {"forge"}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the two conclusions ---------------------------------------------------

@fixture("honoured", "pass_regid_honoured")
def _():
    # fo11: B == R == 0x80, G == 0x00 -> the regid selects r1 for both reads.
    return full(fo11=dword("fo11", b=0x80, g=0x00, r=0x80))


@fixture("ignored", "negative_regid_ignored")
def _():
    # fo11: B == 0x00 but R == 0x80 -> the two reads of r1 differ, so the regid
    # is not selecting: slot order gave B = r1, G = r2, R = r3.
    return full(fo11=dword("fo11", b=0x00, g=0x00, r=0x80))


@fixture("varying", "pass_varying")
def _():
    log = Log()
    for p in CYCLE:
        log.control()
        if p == "fo11":
            vals = [0xA0000000, 0xA0008000, 0xA0FF00FF]
            log.band(p, 0xA0000000, distinct=3,
                     samples=[vals[0], vals[1], vals[2],
                              vals[2], vals[1], vals[0]])
        else:
            log.band(p, dword(p))
    return log


@fixture("varyingbad", "invalid_varying_unpaired")
def _():
    # fo11 varies, but B != R at one sampled position: the two reads of r1 are
    # not the same value, so "it varies" cannot be read as the regid working.
    log = Log()
    for p in CYCLE:
        log.control()
        if p == "fo11":
            vals = [0xA0000000, 0xA0008000, 0xA00080FF]
            log.band(p, 0xA0000000, distinct=3,
                     samples=[vals[0], vals[1], vals[2],
                              vals[0], vals[1], vals[2]])
        else:
            log.band(p, dword(p))
    return log


# ---- refusals: the test itself was wrong -----------------------------------

@fixture("dupmarker", "invalid_duplicate_marker")
def _():
    # fo8 was asked for and the page held fo7's program: same marker, two names.
    return full(fo8=dword("fo7"))


@fixture("wrongvalue", "invalid_wrong_value")
def _():
    # fo6's dword carries page C's alpha (0xff), which no registered program
    # writes: the page did not hold fo6.
    return full(fo6=0xFF800000)


@fixture("encoding", "invalid_register_encoding")
def _():
    log = Log()
    for p in CYCLE:
        log.control()
        # fo6's words decode to r9/r2/r3, not the r1/r2/r3 the table says.
        enc = (9, 2, 3) if p == "fo6" else None
        log.band(p, dword(p), enc=enc)
    return log


@fixture("degenerate", "invalid_degenerate")
def _():
    return full(fo11=dword("fo11", b=0, g=0, r=0))


@fixture("saturated", "invalid_saturated")
def _():
    return full(fo11=dword("fo11", b=0xFF, g=0xFF, r=0xFF))


@fixture("misattributed", "invalid_misattributed")
def _():
    # A surface histogram at a sequence number that is nobody's surface draw.
    log = full()
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed dwords "
        "-- 0x40000000 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "r0 0x40000000 0x40000000 0x40000000 rm 0x40000000 0x40000000 "
        "0x40000000 seq 999 box 64 stride 1280 tgt 0x95a4b000 mark 1")
    return log


@fixture("forge", "pass_regid_honoured")
def _():
    # The real b678 capture has a surface histogram at seq 263 carrying
    # 0x40404040 -- fo2's constant, which forges fo6's alpha byte -- from the
    # client's own quad. It belongs to no band draw and must NOT be read as a
    # misattributed subject, because it is not a subject: 0x40404040 is fo2's
    # word, not fo6's. This fixture pins that distinction; the `misattributed`
    # fixture pins the other half (a real subject with no draw).
    log = full(fo11=dword("fo11", b=0x80, g=0x00, r=0x80))
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed dwords "
        "-- 0x40404040 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "r0 0x40404040 0x40404040 0x40404040 rm 0x40404040 0x40404040 "
        "0x40404040 seq 263 box 64 stride 1280 tgt 0x95a51000 mark 1")
    return log


@fixture("wrongimage", "invalid_wrong_image")
def _():
    log = full()
    log.ident = ("OP2 GPU8916 F4b-2b: b677 SCAN r4-r12 + DISCRIM -- fo7/fo8/fo9 "
                 "scan r4-r6/r7-r9/r10-r12")
    return log


# ---- refusals: the measurement is incomplete ------------------------------

@fixture("missinghist", "partial_missing_program")
def _():
    log = Log()
    for p in CYCLE:
        log.control()
        log.band(p, dword(p), hist=(p != "fo11"))
    return log


@fixture("nohist", "partial_no_histogram")
def _():
    log = Log()
    for p in CYCLE:
        log.control()
        log.band(p, dword(p), hist=False)
    return log


@fixture("noband", "partial_no_band")
def _():
    log = Log()
    log.control()
    return log


@fixture("noenc", "partial_no_encoding_evidence")
def _():
    log = Log()
    for p in CYCLE:
        log.control()
        log.band(p, dword(p), band_line=False)
    return log


# ---- refusals: the GPU did not finish -------------------------------------

@fixture("noretire", "gpu_no_retire")
def _():
    log = Log()
    for p in CYCLE:
        log.control(landed=3)
        log.band(p, dword(p), landed=3)
    return log


@fixture("nocapture", "gpu_no_capture")
def _():
    log = full()
    log.captured = False
    return log


@fixture("geometry", "gpu_geometry_regressed")
def _():
    log = Log()
    for p in CYCLE:
        log.control()
        log.band(p, dword(p), changed=0)
    return log


@fixture("nolog", "invalid_no_log")
def _():
    return None


def run(name):
    fn, expect = FIXTURES[name]
    path = os.path.join(OUT, "b678fx-%s-cycle.log" % name)
    log = fn()
    if log is None:
        if os.path.exists(path):
            os.remove(path)
    else:
        with open(path, "w") as fh:
            fh.write(log.text())
    res = subprocess.run(
        [os.path.join(ROOT, "tools", "b678-verdict.sh"), "b678fx-%s" % name],
        capture_output=True, text=True)
    lines = [l for l in res.stdout.splitlines() if l.startswith("VERDICT:")]
    tokens = [l.split()[1] for l in lines]
    return tokens, expect, res.stdout.strip()


def main(argv):
    keep = "--keep" in argv
    print("%-14s %-6s %-30s %s" % ("FIXTURE", "LINES", "VERDICT", "EXPECTED"))
    print("-" * 96)
    fail = 0
    seen = {}
    for name in FIXTURES:
        tokens, expect, raw = run(name)
        if len(tokens) != 1:
            print("%-14s %-6d %-30s %s" % (name, len(tokens),
                                           ",".join(tokens) or "NONE", expect))
            print("   !! NOT EXCLUSIVE -- %d verdict lines; a harness that can "
                  "say two things about one log is ambiguous" % len(tokens))
            fail += 1
            continue
        tok = tokens[0]
        ok = (tok == expect)
        print("%-14s %-6d %-30s %s%s" % (name, 1, tok, expect,
                                         "" if ok else "   <-- MISMATCH"))
        if not ok:
            print("   " + raw.replace("\n", "\n   "))
            fail += 1
        if tok in seen and name not in ALLOW_DUP:
            print("   !! SAME VERDICT AS %r -- one of the two outcomes is "
                  "unreachable, so one fixture proves nothing" % seen[tok])
            fail += 1
        elif tok in seen:
            print("   (shares %r on purpose: this fixture proves the fault does "
                  "NOT fire)" % tok)
        seen[tok] = name
        if not keep:
            path = os.path.join(OUT, "b678fx-%s-cycle.log" % name)
            if os.path.exists(path):
                os.remove(path)
    print("-" * 96)
    print("fixtures %d, distinct verdicts %d (%d deliberate duplicate)" % (
        len(FIXTURES), len(seen), len(ALLOW_DUP)))
    if fail:
        print("RESULT: FAIL (%d)" % fail)
        return 1
    print("RESULT: PASS -- every fixture produced its own verdict, and no two "
          "shared one.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
