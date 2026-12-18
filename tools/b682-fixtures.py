#!/usr/bin/env python3
"""b682-fixtures.py -- prove the b682 harness before spending a boot on it.

    tools/b682-fixtures.py            build the fixtures, run the verdict, report
    tools/b682-fixtures.py --keep     leave out/b682fx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite -- b679's and b680's both did. b681 gets the same
treatment: every token reachable, every guard made to fire, and no two
fixtures sharing a verdict unless sharing is the point.

WHAT b682 ADDS THAT CAN GO WRONG.

The question is new: does the IJ interpolator deliver the fragment coordinate?
The harness must distinguish three worlds:

  * the change was NOT carried by the stream -- a capture that reads exactly
    like b680's flat box and would be a false `pass_ij_flat` (`nowitness`,
    `witnesswrong`);
  * the change was carried and the box is still flat (`flat`) -> pass_ij_flat;
  * the change was carried and the box now has a place (`colramp`, `rowband`,
    `mixedprogram`) -> pass_clip_ramp.

The witness line is the precondition: it must be present AND carry the two
values `tools/ir3.py ij b682` derives from a3xx.xml. A fixture proves both
ways it can fail.

THE BASELINE IS b680's CAPTURE. Every flat box uses the measured b680 dwords
(fo6 0x40400000, fo7 0x60400000, fo8 0x70400000, fo11 0xa0400000). `flat`
therefore asserts the prediction, not a measurement, and is labelled so.

Each fixture is written as out/b682fx-<name>-cycle.log and read by
tools/b682-verdict.sh <name>, i.e. through the same entry point a real capture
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
IDENT = {t: ir3.build(t)["ident"] for t in ("b680", "b681", "b682")}
CYCLE = {t: ir3.build(t)["cycle"] for t in ("b680", "b681", "b682")}
IJ = ir3.build("b682")
CLIP = IJ["clip"]
H3 = IJ["hlsq3"]

PHYS = "0x95a6c000"
OTHER_PHYS = "0x978f6000"
FULL = (0, 63, 0, 63)


def dword(prog, b=0x00, g=0x00, r=0x80):
    return ((MARK[prog] << 24) | ((r & 0xFF) << 16) |
            ((g & 0xFF) << 8) | (b & 0xFF))


# b680's measured dwords, every box flat. This is the world b682 predicts it
# will reproduce only if the IJ enable is NOT the lever; `flat` is a
# prediction, and the file says so.
BASE = {
    "fo6":  [(dword("fo6", b=0x00, g=0x00, r=0x40), 4096) + FULL],
    "fo7":  [(dword("fo7", b=0x00, g=0x00, r=0x40), 4096) + FULL],
    "fo8":  [(dword("fo8", b=0x00, g=0x00, r=0x40), 4096) + FULL],
    "fo11": [(dword("fo11", b=0x00, g=0x00, r=0x40), 4096) + FULL],
}


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b682"):
        self.build = build
        self.lines = []
        self.seq = 100
        self.captured = True
        self.ident = IDENT[build]
        self.cycle = CYCLE[build]
        self.bbox = True        # False drops the field, as a b680 image would
        self.witness = "full"   # "full" | "ident" | "wrong" | "none"
        self.inherit = False    # True adds b680's inherited identity line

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
            # the driver's `distinct` is hn -- the number of the four slots
            # that were filled -- not the true number of values; the rest is
            # `other`.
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
        if self.build == "b682":
            # A build prints its predecessor's identity line too (the b681
            # image prints `b680 BOX SHAPE` once and `b681 IJ PERSP` 2x per
            # draw). The identity scan must take the LAST match, not the first.
            if self.inherit:
                out.append(IDENT["b680"])
            if self.witness == "full":
                out.append(
                    "OP2 GPU8916 F4b-2d: b682 IJ CLIP ONLY band 1242x512 "
                    "clip 0x%08x hlsq3 0x%08x -- IJ_PERSP_CENTER kept, "
                    "HLSQ_CONTROL_3 back to 0x3f3f3f3f (no IJ destination); "
                    "third slot R 0x40 = regid was the actor, 0x00 = the "
                    "enable bit alone"
                    % (CLIP, H3))
            elif self.witness == "ident":
                out.append("OP2 GPU8916 F4b-2d: b682 IJ CLIP ONLY")
            elif self.witness == "wrong":
                out.append(
                    "OP2 GPU8916 F4b-2d: b682 IJ CLIP ONLY band 1242x512 "
                    "clip 0x01bb0000 hlsq3 0x3f3f3f3f -- IJ_PERSP_CENTER kept, "
                    "HLSQ_CONTROL_3 back to 0x3f3f3f3f (no IJ destination); "
                    "third slot R 0x40 = regid was the actor, 0x00 = the "
                    "enable bit alone")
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
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the two answers b682 can give ---------------------------------------

@fixture("flat", "pass_clip_only_unchanged")
def _():
    # THE PREDICTION if the IJ enable is NOT the lever: b680's boxes again,
    # same dwords (R = 0x40).
    return full()


@fixture("moved", "pass_clip_only_moved")
def _():
    # THE b681 BOOT'S READING, as a fixture: every box still `1 distinct`
    # but the dword moved from b680's 0x40400000 to 0x40000000 (R 0x40 -> 0x00).
    # For b682 this is the prediction IF THE ENABLE BIT ALONE IS THE ACTOR:
    # with the regid reverted the third slot still reads 0x00.
    return full(fo6=[(dword("fo6", b=0x00, g=0x00, r=0x00), 4096) + FULL],
                fo7=[(dword("fo7", b=0x00, g=0x00, r=0x00), 4096) + FULL],
                fo8=[(dword("fo8", b=0x00, g=0x00, r=0x00), 4096) + FULL],
                fo11=[(dword("fo11", b=0x00, g=0x00, r=0x00), 4096) + FULL])


@fixture("colramp", "pass_clip_ramp")
def _():
    # THE PREDICTION if the IJ path IS the coordinate mechanism: fo6 reads
    # r1.x = the interpolated position, so B = r1.x/1242 steps with the
    # column. The histogram holds four buckets, each a single column of 64
    # fragments, and the remaining 3840 fall into `other`.
    return full(fo6=[
        (dword("fo6", b=0x00, g=0x00, r=0x40), 64, 0, 63, 0, 0),
        (dword("fo6", b=0x01, g=0x00, r=0x40), 64, 0, 63, 1, 1),
        (dword("fo6", b=0x02, g=0x00, r=0x40), 64, 0, 63, 2, 2),
        (dword("fo6", b=0x03, g=0x00, r=0x40), 64, 0, 63, 3, 3),
        (dword("fo6", b=0x04, g=0x00, r=0x40), 3840, 0, 63, 0, 63),
    ])


@fixture("rowband", "pass_clip_ramp")
def _():
    # The same finding on the other axis. Shares pass_clip_ramp on purpose: the
    # token is the finding ("the value has a place"), the message names the
    # axis.
    return full(fo11=[(dword("fo11", b=0x00, g=0x00, r=0x40), 3933) + FULL,
                      (dword("fo11", b=0x00, g=0x00, r=0xFF), 163, 4, 7, 0, 63)])


@fixture("mixedprogram", "pass_clip_ramp")
def _():
    # fo6 ramps, fo7 stays flat: different programs read different registers,
    # so this is the expected result and must NOT be an inconsistency.
    return full(fo6=[
        (dword("fo6", b=0x00, g=0x00, r=0x40), 64, 0, 63, 0, 0),
        (dword("fo6", b=0x01, g=0x00, r=0x40), 64, 0, 63, 1, 1),
        (dword("fo6", b=0x02, g=0x00, r=0x40), 64, 0, 63, 2, 2),
        (dword("fo6", b=0x03, g=0x00, r=0x40), 64, 0, 63, 3, 3),
        (dword("fo6", b=0x04, g=0x00, r=0x40), 3840, 0, 63, 0, 63),
    ])


@fixture("scatter", "partial_clip_unplaced")
def _():
    # 163 fragments spanning the whole box: a scatter. Refuse to place it.
    return full(fo11=[(dword("fo11", b=0x00, g=0x00, r=0x40), 3933) + FULL,
                      (dword("fo11", b=0x00, g=0x00, r=0xFF), 163) + FULL])


@fixture("mixeddraw", "partial_clip_inconsistent")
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
                    log.band(p, [(dword("fo6", b=0x00, g=0x00, r=0x40), 3933) + FULL,
                                 (dword("fo6", b=0x00, g=0x00, r=0xFF), 163, 4, 7, 0, 63)])
            else:
                log.band(p, BASE[p])
    return log


# ---- the witness: the precondition of the whole boot ---------------------

@fixture("nowitness", "invalid_no_ij_witness")
def _():
    # The identity string is in the log but the witness line is not: nothing
    # says the band's stream carried the change, so a flat box must be
    # refused, not reported as pass_ij_flat.
    log = full()
    log.witness = "ident"
    return log


@fixture("witnesswrong", "invalid_ij_not_carried")
def _():
    # The witness line reports the OLD values (clip 0x01bb0000, hlsq3
    # 0x3f3f3f3f): the stream did not carry the change this boot exists to
    # measure.
    log = full()
    log.witness = "wrong"
    return log


@fixture("inherited", "pass_clip_only_unchanged")
def _():
    # THE THIRD BOOT'S HARNESS DEFECT, REPRODUCED: the log opens with the
    # predecessor's identity line (`b680 BOX SHAPE`), as every build prints the
    # line it replaced. The scan must resolve to the NEWEST build (b682), not
    # the first match, or the capture is refused as a wrong image.
    log = full()
    log.inherit = True
    return log


@fixture("b680image", "invalid_wrong_image")
def _():
    # The b680 image, judged by the b682 script: wrong question, wrong tokens.
    log = full()
    log.build = "b680"
    log.ident = IDENT["b680"]
    log.cycle = CYCLE["b680"]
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
        log.band(p, BASE[p], hist_phys=OTHER_PHYS if p == "fo6" else None)
    return log


@fixture("misattributed", "invalid_misattributed")
def _():
    log = full()
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed -- "
        "0x40000000 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "seq 999 box 64 tgt 0x95a6c000 mark 1")
    log.lines.append(
        "OP2 GPU8916 F4b: surface bbox seq 999 -- 0x40000000/4096/r0-63/c0-63 "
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
    # fo7 ran and retired, its histogram line is missing: a missing
    # measurement is not a constant one.
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=(p != "fo7"))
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
    # THE FIRST b681 BOOT'S FAILURE, REPRODUCED (b682 inherits the rule): a 0-byte log. Nothing was
    # read, so the marker is absent because nothing arrived -- the verdict
    # must refuse on the size (gpu_no_capture), never call it a wrong image
    # (the b633 rule).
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
    path = os.path.join(OUT, "b682fx-%s-cycle.log" % name)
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
        [os.path.join(ROOT, "tools", "b682-verdict.sh"), "b682fx-%s" % name],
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
            path = os.path.join(OUT, "b682fx-%s-cycle.log" % name)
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
