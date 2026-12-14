#!/usr/bin/env python3
"""b680-fixtures.py -- prove the b680 harness before spending a boot on it.

    tools/b680-fixtures.py            build the fixtures, run the verdict, report
    tools/b680-fixtures.py --keep     leave out/b680fx-* on disk

WHY THIS EXISTS, AGAIN. The b679 suite caught two harness defects before the
boot and the capture then exposed three more. The lesson is not "write more
fixtures", it is that a harness which has never been shown to produce each of
its own verdicts has not been written. So b680 gets the same treatment as b678
and b679: every token reachable, every guard made to fire, and no two fixtures
allowed to share a verdict unless sharing is the point.

WHAT b680 ADDS THAT CAN GO WRONG.

The histogram now carries a `bbox` field: for each of its four slots, the
bounding box of the fragments that produced that value. The verdict classifies
every joined draw as flat (one value), placed (a second value inside a proper
sub-rectangle) or unplaced (a second value spanning the whole box), and
aggregates OVER PROGRAMS.

Three ways that can be wrong, and each has a fixture:

  * reading a shape out of a line that has no `bbox` at all -- i.e. from an
    image that predates the measurement (`nobbox`);
  * calling a scatter "placed" because its count is small (`scatter`);
  * calling one program's flatness and another program's second value an
    inconsistency -- different programs may legitimately differ, and only the
    SAME program disagreeing with itself is a fault (`mixedprogram` vs
    `mixeddraw`).

THE BASELINE IS b678's CAPTURE. There is no b680 capture yet, so the baseline
world is the one b680 is trying to reproduce: every box `1 distinct`, with
b678's measured dwords (fo6 0x40400000, fo7 0x60400000, fo8 0x70400000,
fo11 0xa0400000). `flat` therefore asserts the prediction, not a measurement,
and it is labelled that way.

Each fixture is written as out/b680fx-<name>-cycle.log and read by
tools/b680-verdict.sh <name>, i.e. through the same entry point a real capture
uses.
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
IDENT = {t: ir3.build(t)["ident"] for t in ("b678", "b679", "b680")}
CYCLE = {t: ir3.build(t)["cycle"] for t in ("b678", "b679", "b680")}

PHYS = "0x95a6c000"
OTHER_PHYS = "0x978f6000"
FULL = (0, 63, 0, 63)


def dword(prog, b=0x00, g=0x00, r=0x80):
    return ((MARK[prog] << 24) | ((r & 0xFF) << 16) |
            ((g & 0xFF) << 8) | (b & 0xFF))


# b678's measured dwords, every box flat. This is the world b680 predicts it
# will reproduce; `flat` is a prediction, and the file says so.
BASE = {
    "fo6":  [(dword("fo6", b=0x00, g=0x00, r=0x40), 4096) + FULL],
    "fo7":  [(dword("fo7", b=0x00, g=0x00, r=0x40), 4096) + FULL],
    "fo8":  [(dword("fo8", b=0x00, g=0x00, r=0x40), 4096) + FULL],
    "fo11": [(dword("fo11", b=0x00, g=0x00, r=0x40), 4096) + FULL],
}


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b680"):
        self.build = build
        self.lines = []
        self.seq = 100
        self.captured = True
        self.ident = IDENT[build]
        self.cycle = CYCLE[build]
        self.bbox = True        # False drops the field, as a b678 image would

    def band(self, prog, top, landed=4, hist=True, enc=None, band_line=True,
             cat=None, refused=False, phys=None, hist_phys=None,
             hist_box=64, seq_override=None):
        if refused:
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 REFUSED by "
                "drawSurface -- the reason is the line above this one")
            return self
        s0 = self.seq
        s1 = s0 + 2
        self.seq = s1
        phys = phys or PHYS
        rb, rg, rr = enc if enc else READS[prog]
        if band_line:
            w = ir3.program(PROG[prog])
            if self.build == "b678":
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b674 BAND 1242x512 prog "
                    "ca_uber_fragment_lp0_cp0_%s src1 0x%08x 0x%08x 0x%08x "
                    "-> B r%d.x G r%d.x R r%d.x -- no texel is predicted"
                    % (prog, w[0], w[2], w[4], rb, rg, rr))
            else:
                c = cat if cat else (CAT[prog],) * 3
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b674 BAND 1242x512 prog "
                    "ca_uber_fragment_lp0_cp0_%s cat %d%d%d src 0x%08x 0x%08x "
                    "0x%08x -> B r%d.x G r%d.x R r%d.x -- no texel predicted; "
                    "fields decoded from the words"
                    % (prog, c[0], c[1], c[2], w[0], w[2], w[4], rb, rg, rr))
        first = top[0][0] if top else 0
        self.lines.append(
            "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys %s "
            "landed %u changed %u/4096 first 0x%08x rows 0..63 cols 0..63 "
            "outside 1 us 41286 lock 1 waited 0 band 1242x512 seq %u..%u "
            "prog ca_uber_fragment_lp0_cp0_%s"
            % (phys, landed, sum(t[1] for t in top) if landed == 4 else 0,
               first, s0, s1, prog))
        if hist:
            hs = s0 + 1 if seq_override is None else seq_override
            slots = list(top[:4])
            other = sum(t[1] for t in top[4:])
            while len(slots) < 4:
                slots.append((0x00000000, 0, 0, 0, 0, 0))
            distinct = len([t for t in top if t[1] > 0])
            seen = sum(t[1] for t in top)
            # TWO MESSAGES, as the driver prints them. The console truncates a
            # message at SERIAL_CONS_BUF_SIZE (256), so a single line carrying
            # both the histogram and the bbox loses the bbox -- which is what
            # the first b680 boot did.
            fmt = ("OP2 GPU8916 F4b: surface histogram: %u distinct in %u "
                   "changed -- " + " ".join(["0x%08x x%u"] * 4) +
                   " other %u seq %u box %u tgt %s mark 1")
            self.lines.append(fmt % ((distinct, seen) +
                                     tuple(v for sl in slots for v in sl[:2]) +
                                     (other, hs, hist_box, hist_phys or phys)))
            if self.bbox:
                bfmt = ("OP2 GPU8916 F4b: surface bbox seq %u -- " +
                        " ".join(["0x%08x/%u/r%u-%u/c%u-%u"] * 4))
                self.lines.append(bfmt % ((hs,) + tuple(v for sl in slots for v in sl)))
        return self

    def control(self, landed=4):
        if landed == 4:
            self.lines.append(
                "OP2 GPU8916 F4b: control: fences 4/4 rbbm 0x80004001 busy "
                "HI,CP_NRT,GPU rptr 14713 wptr 14713")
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


def full(cycles=1, bbox=True, **over):
    log = Log()
    log.bbox = bbox
    for _ in range(cycles):
        for p in log.cycle:
            log.control()
            log.band(p, over.get(p, BASE[p]))
    return log


FIXTURES = {}
ALLOW_DUP = {
    "colband": "same fault",
    "b679image": "does not fire",
    "misattributed": "same fault",
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the two answers b680 can give ---------------------------------------

@fixture("flat", "pass_box_flat")
def _():
    # THE PREDICTION, not a measurement: b678's boxes, restored. If the boot
    # returns this, b679's bimodality was the cycle/arm.
    return full()


@fixture("rowband", "pass_box_region")
def _():
    # A second value confined to rows 4..7 across every column. This is what
    # "the value depends on y" looks like in a bounding box.
    return full(fo11=[(dword("fo11", b=0x00, g=0x00, r=0x40), 3933) + FULL,
                      (dword("fo11", b=0x00, g=0x00, r=0xFF), 163, 4, 7, 0, 63)])


@fixture("colband", "pass_box_region")
def _():
    # The same second value confined to columns 40..47 -- the other axis. It
    # shares `pass_box_region` on purpose: the TOKEN is the same because the
    # finding is the same ("the value has a place"), and it is the message that
    # names which axis. A verdict token that multiplied per axis would be
    # encoding the observation in the token instead of in the text.
    return full(fo11=[(dword("fo11", b=0x00, g=0x00, r=0x40), 3933) + FULL,
                      (dword("fo11", b=0x00, g=0x00, r=0xFF), 163, 0, 63, 40, 47)])


@fixture("scatter", "partial_box_uninformative")
def _():
    # 163 fragments spanning the whole box: a scatter. The count is small and
    # the bbox is the whole box, so nothing can be said about where it is --
    # and calling that "placed" because the count is small is the fault this
    # fixture exists to catch.
    return full(fo11=[(dword("fo11", b=0x00, g=0x00, r=0x40), 3933) + FULL,
                      (dword("fo11", b=0x00, g=0x00, r=0xFF), 163) + FULL])


# ---- the two kinds of disagreement, which are NOT the same --------------

@fixture("mixedprogram", "pass_box_region")
def _():
    # fo6 flat, fo11 with a placed second value. Different programs read
    # different registers, so this is expected and must NOT be called an
    # inconsistency. Same token as `rowband` on purpose: the finding is the
    # same one.
    return full(fo6=[(dword("fo6", b=0x00, g=0x00, r=0x40), 4096) + FULL],
                fo11=[(dword("fo11", b=0x00, g=0x00, r=0x40), 3933) + FULL,
                      (dword("fo11", b=0x00, g=0x00, r=0xFF), 163, 4, 7, 0, 63)])


@fixture("mixeddraw", "partial_box_inconsistent")
def _():
    # The SAME program flat in one draw and not in the next. The box is then
    # not a property of the program, and no shape measured here can be
    # attributed to a fragment.
    log = Log()
    seen = 0
    # TWO CYCLES, because one cycle draws fo6 once and a program cannot disagree
    # with itself in a single draw.
    for _ in range(2):
        for p in log.cycle:
            log.control()
            if p == "fo6":
                seen += 1
                if seen == 1:
                    log.band(p, BASE[p])
                else:
                    log.band(p, [(dword("fo6", b=0x00, g=0x00, r=0x40), 3933) + FULL,
                                 (dword("fo6", b=0x00, g=0x00, r=0xFF), 163, 4, 7, 0, 63)])
            else:
                log.band(p, BASE[p])
    return log


# ---- refusals: the measurement is not there -----------------------------

@fixture("nobbox", "invalid_no_bbox")
def _():
    # A histogram with no bbox field: an image that predates the measurement.
    # Reading a shape out of it would be inventing one.
    return full(bbox=False)


@fixture("b679image", "invalid_wrong_image")
def _():
    # The b679 image, judged by the b680 script. Its tokens describe a
    # different question and it has no bbox, so it must be refused as the
    # wrong image rather than read as a flat box.
    log = full()
    log.ident = IDENT["b679"]
    return log


@fixture("wrongtarget", "invalid_misattributed")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist_phys=OTHER_PHYS if p == "fo6" else None)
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


@fixture("encoding", "invalid_register_encoding")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], enc=(9, 3, 1) if p == "fo6" else None)
    return log


@fixture("category", "invalid_category_encoding")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], cat=(1, 1, 1) if p == "fo6" else None)
    return log


@fixture("wrongvalue", "invalid_wrong_value")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo6":
            log.band(p, [(dword("fo6", b=0x00, g=0x00, r=0x40), 4000) + FULL,
                         (0xFF800000, 96) + FULL])
        else:
            log.band(p, BASE[p])
    return log


@fixture("dupmarker", "invalid_duplicate_marker")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, [(dword("fo11", b=0x00, g=0x00, r=0x40), 4096) + FULL]
                if p == "fo6" else BASE[p])
    return log


@fixture("misattributed", "invalid_misattributed")
def _():
    log = full()
    # A subject-marked box at a sequence number no band draw used. It carries a
    # real fo6 dword, so it can only be a measurement of a draw that this boot
    # cannot name -- which is the fault.
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed -- "
        "0x40000000 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "seq 999 box 64 tgt 0x95a6c000 mark 1")
    log.lines.append(
        "OP2 GPU8916 F4b: surface bbox seq 999 -- 0x40000000/4096/r0-63/c0-63 "
        "0x00000000/0/r0-0/c0-0 0x00000000/0/r0-0/c0-0 0x00000000/0/r0-0/c0-0")
    return log


# ---- refusals: the GPU did not finish ------------------------------------

@fixture("refused", "gpu_band_refused")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], refused=(p == "fo7"))
    return log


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
        log.band(p, [(0x40000000, 0) + FULL])
    return log


@fixture("nolog", "invalid_no_log")
def _():
    return None


def run(name):
    fn, expect = FIXTURES[name]
    path = os.path.join(OUT, "b680fx-%s-cycle.log" % name)
    log = fn()
    if log is None:
        if os.path.exists(path):
            os.remove(path)
    else:
        with open(path, "w") as fh:
            fh.write(log.text())
    res = subprocess.run(
        [os.path.join(ROOT, "tools", "b680-verdict.sh"), "b680fx-%s" % name],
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
            print("   !! NOT EXCLUSIVE -- %d verdict lines" % len(tokens))
            fail += 1
            continue
        tok = tokens[0]
        ok = (tok == expect)
        print("%-16s %-6d %-34s %s%s" % (name, 1, tok, expect,
                                         "" if ok else "   <-- MISMATCH"))
        if not ok:
            print("   " + raw.replace("\n", "\n   "))
            fail += 1
        prev = seen.get(tok)
        if prev and name not in ALLOW_DUP and prev not in ALLOW_DUP:
            print("   !! SAME VERDICT AS %r -- one of the two outcomes is "
                  "unreachable, so one fixture proves nothing" % prev)
            fail += 1
        elif prev:
            why = ALLOW_DUP.get(name) or ALLOW_DUP.get(prev)
            print("   (shares %r with %r on purpose -- %s)" % (tok, prev, why))
        seen[tok] = name
        if not keep:
            path = os.path.join(OUT, "b680fx-%s-cycle.log" % name)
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
