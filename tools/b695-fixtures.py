#!/usr/bin/env python3
"""b695-fixtures.py -- prove the b695 harness before spending a boot on it.

    tools/b695-fixtures.py            build the fixtures, run the verdict, report
    tools/b695-fixtures.py --keep     leave out/b695fx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite. b695 gets the same treatment: every token
reachable, every guard made to fire, and no two fixtures sharing a verdict
unless sharing is the point.

WHAT b695 ADDS THAT CAN GO WRONG.

b695 runs b684's exact stream (fo6/fo7/fo8/fo11, hlsq1 0x02040100, clip
0x018b0000, hlsq3 0x3f3f3f3f) with one change: the SP's FULLREGFOOTPRINT is
fd3's value for the program (VS 2, FS 4) instead of 1.

  * the change was NOT carried by the stream -- a capture that reads exactly
    like b684's and would be a false `pass_fragcoord_flat_b684`
    (`nowitness`, `witnesswrong`, `wrongfp`);
  * the change was carried and the box is still flat (`flat`, `moved`);
  * the change was carried and the box now has a place (`colramp`, `rowband`,
    `mixedprogram`) -> pass_fragcoord_ramp;
  * fo7/fo8 are outside a 4-register footprint and must NOT be judged
    (`notjudged`, `notjudgedhist`).

The witness line is the precondition: it must be present AND carry the three
coordinate values `tools/ir3.py ij b695` / `hlsq1 b695` derive and the two
footprint values `tools/ir3.py fp b695` gives (4 2). A fixture proves each way
it can fail.

THE BASELINE IS b684's CAPTURE (out/b684-cycle.log): every box 1 distinct at
0x40404040 / 0x60404040 / 0x70404040 / 0xa0404040 -- A = marker, B = G = R =
0x40. `flat` therefore asserts the prediction, not a measurement.

Each fixture is written as out/b695fx-<name>-cycle.log and read by
tools/b695-verdict.sh <name>, i.e. through the same entry point a real capture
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
TAGS = ("b680", "b681", "b683", "b684", "b685", "b694", "b695")
IDENT = {t: ir3.build(t)["ident"] for t in TAGS}
CYCLE = {t: ir3.build(t)["cycle"] for t in TAGS}
B5 = ir3.build("b695")
CLIP = B5["clip"]
H3 = B5["hlsq3"]
H1 = B5["hlsq1"]
FSP = B5["fsfp"]
VSP = B5["vsfp"]

PHYS = "0x95a6c000"
OTHER_PHYS = "0x978f6000"
FULL = (0, 63, 0, 63)


def dword(prog, b=0x40, g=0x40, r=0x40):
    return ((MARK[prog] << 24) | ((r & 0xFF) << 16) |
            ((g & 0xFF) << 8) | (b & 0xFF))


# b684's measured flat dword: A = marker, B = G = R = 0x40 (out/b684-cycle.log).
BASE = {
    "fo6":  [(dword("fo6"), 4096) + FULL],
    "fo7":  [(dword("fo7"), 4096) + FULL],
    "fo8":  [(dword("fo8"), 4096) + FULL],
    "fo11": [(dword("fo11"), 4096) + FULL],
}


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b695"):
        self.build = build
        self.lines = []
        self.seq = 100
        self.captured = True
        self.ident = IDENT[build]
        self.cycle = CYCLE[build]
        self.bbox = True        # False drops the field, as a b680 image would
        self.witness = "full"   # "full" | "ident" | "wrong" | "wrongfp" | "none"
        self.inherit = False    # True adds the predecessor's identity line
        self.ident_line = True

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
            distinct = len([t for t in top[:4] if t[1] > 0])
            seen = sum(t[1] for t in top)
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
        if self.build in ("b684", "b685", "b695"):
            if self.inherit:
                out.append(IDENT["b694"])
            if self.ident_line:
                out.append(self.ident + " -- the band runs b684's "
                           "fo6/fo7/fo8/fo11 probe with fd3's register "
                           "footprint: VS FULLREGFOOTPRINT 2, FS 4 (was 1 "
                           "and 1)")
            if self.witness == "full":
                out.append(
                    "OP2 GPU8916 F4b-2d: b695 FOOTPRINT band 1242x512 "
                    "hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z "
                    "clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u"
                    % (H1, CLIP, H3, FSP, VSP))
            elif self.witness == "ident":
                out.append("OP2 GPU8916 F4b-2d: b695 FOOTPRINT -- the band "
                           "runs b684's probe")
            elif self.witness == "wrong":
                out.append(
                    "OP2 GPU8916 F4b-2d: b695 FOOTPRINT band 1242x512 "
                    "hlsq1 0x02040100 XY 4->r1.x ZW 2->r0.z "
                    "clip 0x018b1000 hlsq3 0x3f3f3f3f fsfp %u vsfp %u"
                    % (FSP, VSP))
            elif self.witness == "wrongfp":
                out.append(
                    "OP2 GPU8916 F4b-2d: b695 FOOTPRINT band 1242x512 "
                    "hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z "
                    "clip 0x%08x hlsq3 0x%08x fsfp 1 vsfp 1"
                    % (H1, CLIP, H3))
        else:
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
    "rowband": "same finding, other axis",
    "mixedprogram": "same finding, one program only",
    "misattributed": "same fault",
    "nocapture": "same refusal: cut short instead of empty",
    "inherited": "same finding, log also carries the predecessor's identity",
    "witnessident": "same finding, identity carried by the per-draw witness",
    "noident": "same refusal: no identity line and no witness",
    "wrongfp": "same refusal: the footprint did not move instead of the stream",
    "notjudged": "same finding, fo7/fo8 carry a scatter that is not judged",
    "notjudgedhist": "same finding, fo7/fo8 histograms missing and not required",
    "wrongtarget": "same fault",
    "railminority": "same refusal: the real b695 capture's scatter (count != bbox area) instead of a full-box scatter",
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the answers b695 can give -------------------------------------------

@fixture("flat", "pass_fragcoord_flat_b684")
def _():
    # THE PREDICTION if the footprint is NOT the gate: b684's boxes again,
    # same dwords (A=marker, B=G=R=0x40).
    return full()


@fixture("moved", "pass_fragcoord_flat_moved")
def _():
    # Every box still `1 distinct` but the dword moved (R 0x40 -> 0x00): a
    # value changed yet it is constant over the box.
    return full(fo6=[(dword("fo6", b=0x00, g=0x00, r=0x00), 4096) + FULL],
                fo11=[(dword("fo11", b=0x00, g=0x00, r=0x00), 4096) + FULL])


@fixture("colramp", "pass_fragcoord_ramp")
def _():
    # THE PREDICTION if the footprint IS the gate: fo6 reads r1.x = the
    # fragment coordinate, so B = x/1242 steps with the column.
    return full(fo6=[
        (dword("fo6", b=0x00, g=0x40, r=0x40), 192, 0, 63, 0, 2),
        (dword("fo6", b=0x01, g=0x40, r=0x40), 320, 0, 63, 3, 7),
        (dword("fo6", b=0x02, g=0x40, r=0x40), 320, 0, 63, 8, 12),
        (dword("fo6", b=0x03, g=0x40, r=0x40), 320, 0, 63, 13, 17),
        (dword("fo6", b=0x04, g=0x40, r=0x40), 2944, 0, 63, 0, 63),
    ])


@fixture("rowband", "pass_fragcoord_ramp")
def _():
    # b695 -- a band is FILLED: 4 rows x 64 columns = 256 fragments. The
    # first version used 163 in a 256-cell bbox and the density check
    # (added after the real capture exposed it) refuses that as a scatter.
    return full(fo11=[(dword("fo11"), 3840) + FULL,
                      (dword("fo11", b=0x40, g=0x40, r=0xFF), 256, 4, 7, 0, 63)])


@fixture("mixedprogram", "pass_fragcoord_ramp")
def _():
    # fo6 ramps, fo11 stays flat: different programs read different registers,
    # so this is the expected result and must NOT be an inconsistency.
    return full(fo6=[
        (dword("fo6", b=0x00, g=0x40, r=0x40), 192, 0, 63, 0, 2),
        (dword("fo6", b=0x01, g=0x40, r=0x40), 320, 0, 63, 3, 7),
        (dword("fo6", b=0x02, g=0x40, r=0x40), 320, 0, 63, 8, 12),
        (dword("fo6", b=0x03, g=0x40, r=0x40), 320, 0, 63, 13, 17),
        (dword("fo6", b=0x04, g=0x40, r=0x40), 2944, 0, 63, 0, 63),
    ])


@fixture("scatter", "partial_fragcoord_unplaced")
def _():
    return full(fo11=[(dword("fo11"), 3933) + FULL,
                      (dword("fo11", b=0x40, g=0x40, r=0xFF), 163) + FULL])


@fixture("railminority", "partial_fragcoord_unplaced")
def _():
    # THE b695 CAPTURE'S OWN SHAPE (out/b695-cycle.log): every judged box has
    # THREE values -- the 0x40 modal, a 0x00 and a 0xff minority scattered
    # over the box (bbox almost full, count ~3% of the area). The first
    # classifier called this `placed` because fo6's minority bbox stopped at
    # c62; the density check refuses it as a scatter.
    return full(
        fo6=[(dword("fo6"), 3840) + FULL,
             (dword("fo6", b=0x00), 112) + FULL,
             (dword("fo6", b=0xff), 144, 0, 63, 0, 62)],
        fo11=[(dword("fo11"), 3824) + FULL,
              (dword("fo11", b=0x00), 119) + FULL,
              (dword("fo11", b=0xff), 153) + FULL])


@fixture("mixeddraw", "partial_fragcoord_inconsistent")
def _():
    # The SAME program flat in one draw and not in the next.
    log = Log()
    seen = 0
    for _ in range(2):
        for p in log.cycle:
            log.control()
            if p == "fo6":
                seen += 1
                if seen == 1:
                    log.band(p, BASE[p])
                else:
                    log.band(p, [(dword("fo6"), 3933) + FULL,
                                 (dword("fo6", b=0x40, g=0x40, r=0xFF), 163, 4, 7, 0, 63)])
            else:
                log.band(p, BASE[p])
    return log


# ---- not judged: fo7/fo8 are outside a 4-register footprint ---------------

@fixture("notjudged", "pass_fragcoord_flat_b684")
def _():
    # fo7/fo8 carry a scatter-shaped box: outside the 4-register footprint
    # they are listed, never classified, so the verdict must ignore them.
    return full(fo7=[(dword("fo7"), 3933) + FULL,
                     (dword("fo7", b=0xFF, g=0x00, r=0x00), 163) + FULL],
                fo8=[(dword("fo8", b=0x00, g=0xFF, r=0x00), 100, 0, 63, 0, 3),
                     (dword("fo8", b=0x00, g=0x00, r=0xFF), 3996) + FULL])


@fixture("notjudgedhist", "pass_fragcoord_flat_b684")
def _():
    # fo7/fo8 histograms missing: not judged, so not required.
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=(p not in ("fo7", "fo8")))
    return log


# ---- the witness: the precondition of the whole boot ---------------------

@fixture("nowitness", "invalid_no_footprint_witness")
def _():
    log = full()
    log.witness = "ident"
    return log


@fixture("witnesswrong", "invalid_footprint_not_carried")
def _():
    # The witness reports the wrong clip (0x018b1000, b685's): the stream was
    # not b684's.
    log = full()
    log.witness = "wrong"
    return log


@fixture("wrongfp", "invalid_footprint_not_carried")
def _():
    # The witness reports the OLD footprint 1/1: the bind did not write fd3's
    # values, so this boot cannot say anything about the footprint.
    log = full()
    log.witness = "wrongfp"
    return log


@fixture("inherited", "pass_fragcoord_flat_b684")
def _():
    log = full()
    log.inherit = True
    return log


@fixture("witnessident", "pass_fragcoord_flat_b684")
def _():
    log = full()
    log.ident_line = False
    return log


@fixture("noident", "invalid_wrong_image")
def _():
    log = full()
    log.ident_line = False
    log.witness = "none"
    return log


@fixture("b694image", "invalid_wrong_image")
def _():
    log = full()
    log.build = "b694"
    log.ident = IDENT["b694"]
    log.cycle = CYCLE["b694"]
    return log


# ---- refusals: the measurement is not there -----------------------------

@fixture("nobbox", "invalid_no_bbox")
def _():
    return full(bbox=False)


@fixture("wrongtarget", "invalid_misattributed")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist_phys=OTHER_PHYS if p == "fo11" else None)
    return log


@fixture("misattributed", "invalid_misattributed")
def _():
    log = full()
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed -- "
        "0xa0404040 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "seq 999 box 64 tgt 0x95a6c000 mark 1")
    log.lines.append(
        "OP2 GPU8916 F4b: surface bbox seq 999 -- 0xa0404040/4096/r0-63/c0-63 "
        "0x00000000/0/r0-0/c0-0 0x00000000/0/r0-0/c0-0 0x00000000/0/r0-0/c0-0")
    return log


@fixture("nohist", "partial_no_histogram")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=False)
    return log


@fixture("missingprog", "partial_missing_program")
def _():
    # fo6 ran and retired, its histogram line is missing: a missing
    # measurement is not a constant one.
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=(p != "fo6"))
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
            log.band(p, [(dword("fo6"), 4000) + FULL, (0xFF404040, 96) + FULL])
        else:
            log.band(p, BASE[p])
    return log


@fixture("dupmarker", "invalid_duplicate_marker")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, [(dword("fo11"), 4096) + FULL] if p == "fo6" else BASE[p])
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


@fixture("empty", "gpu_no_capture")
def _():
    return ""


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
    path = os.path.join(OUT, "b695fx-%s-cycle.log" % name)
    log = fn()
    if log is None:
        if os.path.exists(path):
            os.remove(path)
    elif isinstance(log, str):
        with open(path, "w") as fh:
            fh.write(log)
    else:
        with open(path, "w") as fh:
            fh.write(log.text())
    res = subprocess.run(
        [os.path.join(ROOT, "tools", "b695-verdict.sh"), "b695fx-%s" % name],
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
            path = os.path.join(OUT, "b695fx-%s-cycle.log" % name)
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
