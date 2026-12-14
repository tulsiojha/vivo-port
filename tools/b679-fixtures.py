#!/usr/bin/env python3
"""b679-fixtures.py -- prove the b679 harness before spending a boot on it.

    tools/b679-fixtures.py            build the fixtures, run the verdict, report
    tools/b679-fixtures.py --keep     leave out/b679fx-* on disk

WHY THIS EXISTS. The harness that reads a capture is code, and in this series it
has been wrong five times: b676 run 1 attributed a histogram to the wrong
program, b673 and b674 each read another program's dword, b677's expected values
came from a comment that was itself wrong, and b678's own fixture set caught its
own control line and its own `printf | grep` filename bug. None were hardware
faults.

b679 adds three guards that exist because `mov` is a BIT COPY where `mul` was
scaled by 1/1242, so values at or above 1.0 saturate:
`invalid_cat1_saturated_pair`, `invalid_mov_noop`, `invalid_control_changed`.
Each of them can be wrong in a way that matters:
  * a no-op guard that fires on a good boot wastes a boot;
  * a no-op guard that is MISSING turns "the instruction did not run" into
    "the field is ignored" -- the exact false negative this boot is for.
So each guard gets a fixture that makes it fire, and a baseline that proves it
does not fire on a good boot.

THE LOG IS BUILT FROM THE ENCODER, NOT FROM MEMORY. The `src` words and the
`cat` triple in every synthetic band line come from tools/ir3.py's own program
table, so a fixture cannot assert a word the driver would never emit. That is
the b678 lesson ("a string you remember is not a string the code emits") made
structural: there is nothing to remember.

Each fixture is written as out/b679fx-<name>-cycle.log and read by
tools/b679-verdict.sh <name>, i.e. through the same entry point a real capture
uses. Nothing here reaches into the verdict's internals.
"""

import importlib.util
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "out")

_spec = importlib.util.spec_from_file_location(
    "ir3", os.path.join(ROOT, "tools", "ir3.py"))
ir3 = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ir3)

PROG = {p["name"]: p for p in ir3.PROGS}
MARK = {n: p["marker"] for n, p in PROG.items()}
READS = {n: (p["reads"][0][0], p["reads"][1][0], p["reads"][2][0])
         for n, p in PROG.items()}
CAT = {n: p.get("cat", 2) for n, p in PROG.items()}
IDENT = {"b678": ir3.build("b678")["ident"], "b679": ir3.build("b679")["ident"]}
CYCLE = {"b678": ir3.build("b678")["cycle"], "b679": ir3.build("b679")["cycle"]}


def dword(prog, b=0x00, g=0x00, r=0x80):
    return ((MARK[prog] << 24) | ((r & 0xFF) << 16) |
            ((g & 0xFF) << 8) | (b & 0xFF))


# A coherent world in which the cat1 field IS honoured and the cat2 control is
# intact: fo12 reads r1 into B and R (both 0x00) and r3 into G (0xff, because a
# bit copy of a value the mul path puts at ~311 saturates); fo11 reads r1 into B
# and R too, but through mul, so B = 0x00 and R = 0xff -- which is b678's
# measurement. fo6 keeps its b674-b678 reading.
BASE = {
    "fo12": dword("fo12", b=0x00, g=0xFF, r=0x00),
    "fo11": dword("fo11", b=0x00, g=0x00, r=0xFF),
    "fo6":  dword("fo6",  b=0x00, g=0x00, r=0x40),
    "fo7":  dword("fo7",  b=0x00, g=0x00, r=0x40),
    "fo8":  dword("fo8",  b=0x00, g=0x00, r=0x40),
}


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b679"):
        self.build = build
        self.lines = []
        self.seq = 100          # drawInto()'s counter; 2 per band draw
        self.captured = True
        self.ident = IDENT[build]
        self.style = build      # which band-line shape the driver printed
        self.cycle = CYCLE[build]

    def band(self, prog, dw, distinct=1, changed=4096, landed=4, hist=True,
             enc=None, hist_seq=None, band_line=True, samples=None,
             cat=None, style=None):
        s0 = self.seq
        s1 = s0 + 2
        self.seq = s1
        rb, rg, rr = enc if enc else READS[prog]
        if band_line:
            w = ir3.program(PROG[prog])
            style = style or self.style
            if style == "b678":
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b674 BAND 1242x512 prog "
                    "ca_uber_fragment_lp0_cp0_%s src1 0x%08x 0x%08x 0x%08x "
                    "-> B r%d.x G r%d.x R r%d.x -- no texel is predicted; the "
                    "registers are decoded from the words above, not from a "
                    "comment" % (prog, w[0], w[2], w[4], rb, rg, rr))
            elif cat == "none":
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b674 BAND 1242x512 prog "
                    "ca_uber_fragment_lp0_cp0_%s src 0x%08x 0x%08x 0x%08x "
                    "-> B r%d.x G r%d.x R r%d.x -- no texel predicted; fields "
                    "decoded from the words"
                    % (prog, w[0], w[2], w[4], rb, rg, rr))
            else:
                c = cat if cat else (CAT[prog],) * 3
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b674 BAND 1242x512 prog "
                    "ca_uber_fragment_lp0_cp0_%s cat %d%d%d src 0x%08x 0x%08x "
                    "0x%08x -> B r%d.x G r%d.x R r%d.x -- no texel predicted; "
                    "fields decoded from the words"
                    % (prog, c[0], c[1], c[2], w[0], w[2], w[4], rb, rg, rr))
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
    """Every program in the cycle measured, in the coherent baseline world."""
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, over.get(p, BASE[p]))
    return log


FIXTURES = {}
ALLOW_DUP = {"forge"}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the two conclusions about the cat1 path ------------------------------

@fixture("honoured", "pass_cat1_regid_honoured")
def _():
    return full()


@fixture("ignored", "negative_cat1_regid_ignored")
def _():
    # fo12: B = 0x00 but R = 0xff, though both name r1 -> the field is ignored
    # and slot order gave B = slot1, G = slot2, R = slot3.
    return full(fo12=dword("fo12", b=0x00, g=0x00, r=0xFF))


@fixture("varying", "pass_cat1_varying")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo12":
            vals = [0xB0000000, 0xB0008000, 0xB000FF00]
            log.band(p, vals[0], distinct=3,
                     samples=[vals[0], vals[1], vals[2], vals[2], vals[1],
                              vals[0]])
        else:
            log.band(p, BASE[p])
    return log


@fixture("varyingbad", "invalid_varying_unpaired")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo12":
            vals = [0xB0000000, 0xB0008000, 0xB00080FF]   # last one B != R
            log.band(p, vals[0], distinct=3,
                     samples=[vals[0], vals[1], vals[2], vals[0], vals[1],
                              vals[2]])
        else:
            log.band(p, BASE[p])
    return log


# ---- the three new guards, each made to fire ------------------------------

@fixture("saturatedpair", "invalid_cat1_saturated_pair")
def _():
    # B == R == 0xff: r1 >= 1.0 (honoured) and slot1/slot3 both >= 1.0
    # (ignored) are the same observation, so this refuses.
    return full(fo12=dword("fo12", b=0xFF, g=0x00, r=0xFF))


@fixture("movnoop", "invalid_mov_noop")
def _():
    # No channel is 0xff, so the bit copy cannot have run: the dword is stale.
    # WITHOUT this guard the fixture would reach pass_cat1_regid_honoured,
    # because B == R here -- which is exactly the false negative it exists to
    # prevent.
    return full(fo12=dword("fo12", b=0x00, g=0x40, r=0x00))


@fixture("controlchanged", "invalid_control_changed")
def _():
    # The cat2 control with the same three fields reports B == R, which b678
    # measured as B != R in two boots. The instrument moved.
    return full(fo11=dword("fo11", b=0x80, g=0x00, r=0x80))


@fixture("premise", "invalid_premise_no_large_slot")
def _():
    # The control's third slot is 0x00 in this draw, so there is no large value
    # to prove the mov executed with and the no-op test cannot run.
    return full(fo11=dword("fo11", b=0x40, g=0x00, r=0x00))


# ---- refusals: the test itself was wrong -----------------------------------

@fixture("dupmarker", "invalid_duplicate_marker")
def _():
    # fo6's draw carried a 0xb0 dword: same marker, two names.
    return full(fo6=dword("fo12"))


@fixture("wrongvalue", "invalid_wrong_value")
def _():
    return full(fo12=0xFF800000)


@fixture("encoding", "invalid_register_encoding")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        # fo12's words decode to r9/r3/r1, not the r1/r3/r1 the table says.
        log.band(p, BASE[p], enc=(9, 3, 1) if p == "fo12" else None)
    return log


@fixture("category", "invalid_category_encoding")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        # fo12 ran cat2 words while the draw named fo12: the page held another
        # program, and the category is what says so before any dword is read.
        log.band(p, BASE[p], cat=(2, 2, 2) if p == "fo12" else None)
    return log


@fixture("degenerate", "invalid_cat1_degenerate")
def _():
    return full(fo12=dword("fo12", b=0, g=0, r=0))


@fixture("allsaturated", "invalid_cat1_saturated_all")
def _():
    return full(fo12=dword("fo12", b=0xFF, g=0xFF, r=0xFF))


@fixture("misattributed", "invalid_misattributed")
def _():
    log = full()
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed dwords "
        "-- 0xb0000000 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "r0 0xb0000000 0xb0000000 0xb0000000 rm 0xb0000000 0xb0000000 "
        "0xb0000000 seq 999 box 64 stride 1280 tgt 0x95a4b000 mark 1")
    return log


@fixture("forge", "pass_cat1_regid_honoured")
def _():
    # 0x40404040 is fo2's constant, which forges fo6's alpha byte. It is not a
    # subject, because fo6's exclusion list names it -- so a client quad writing
    # it must NOT read as a misattributed measurement. Same outcome as
    # `honoured` on purpose: what it proves is that the fault does NOT fire.
    log = full()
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

@fixture("missingprog", "partial_missing_program")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=(p != "fo12"))
    return log


@fixture("nohist", "partial_no_histogram")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=False)
    return log


@fixture("noband", "partial_no_band")
def _():
    log = Log()
    log.control()
    return log


@fixture("noenc", "partial_no_encoding_evidence")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], band_line=False)
    return log


@fixture("nocat", "partial_no_category_evidence")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], cat="none")
    return log


# ---- refusals: the GPU did not finish -------------------------------------

@fixture("noretire", "gpu_no_retire")
def _():
    log = Log()
    for p in log.cycle:
        log.control(landed=3)
        log.band(p, BASE[p], landed=3)
    return log


@fixture("nocapture", "gpu_no_capture")
def _():
    log = full()
    log.captured = False
    return log


@fixture("geometry", "gpu_geometry_regressed")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], changed=0)
    return log


@fixture("nolog", "invalid_no_log")
def _():
    return None


# ---- the previous build, judged by the same script ------------------------

@fixture("b678image", "negative_regid_ignored")
def _():
    # A b678-shaped capture: different identity, different cycle, no `cat`
    # field. The verdict must pick b678's table from the identity line and
    # reproduce b678's conclusion -- which is what makes this script a
    # generalisation of b678-verdict.sh rather than a divergent copy.
    log = Log(build="b678")
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p])
    return log


def run(name):
    fn, expect = FIXTURES[name]
    path = os.path.join(OUT, "b679fx-%s-cycle.log" % name)
    log = fn()
    if log is None:
        if os.path.exists(path):
            os.remove(path)
    else:
        with open(path, "w") as fh:
            fh.write(log.text())
    res = subprocess.run(
        [os.path.join(ROOT, "tools", "b679-verdict.sh"), "b679fx-%s" % name],
        capture_output=True, text=True)
    lines = [l for l in res.stdout.splitlines() if l.startswith("VERDICT:")]
    tokens = [l.split()[1] for l in lines]
    return tokens, expect, res.stdout.strip()


def main(argv):
    keep = "--keep" in argv
    print("%-16s %-6s %-34s %s" % ("FIXTURE", "LINES", "VERDICT", "EXPECTED"))
    print("-" * 100)
    fail = 0
    seen = {}
    for name in FIXTURES:
        tokens, expect, raw = run(name)
        if len(tokens) != 1:
            print("%-16s %-6d %-34s %s" % (name, len(tokens),
                                           ",".join(tokens) or "NONE", expect))
            print("   !! NOT EXCLUSIVE -- %d verdict lines; a harness that can "
                  "say two things about one log is ambiguous" % len(tokens))
            fail += 1
            continue
        tok = tokens[0]
        ok = (tok == expect)
        print("%-16s %-6d %-34s %s%s" % (name, 1, tok, expect,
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
            path = os.path.join(OUT, "b679fx-%s-cycle.log" % name)
            if os.path.exists(path):
                os.remove(path)
    print("-" * 100)
    print("fixtures %d, distinct verdicts %d (%d deliberate duplicates)" % (
        len(FIXTURES), len(seen), len(ALLOW_DUP)))
    if fail:
        print("RESULT: FAIL (%d)" % fail)
        return 1
    print("RESULT: PASS -- every fixture produced its own verdict, and no two "
          "shared one.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
