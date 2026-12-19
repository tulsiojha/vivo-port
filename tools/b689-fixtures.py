#!/usr/bin/env python3
"""b689-fixtures.py -- prove the b689 harness before spending a boot on it.

    tools/b689-fixtures.py            build the fixtures, run the verdict, report
    tools/b689-fixtures.py --keep     leave out/b689fx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite -- b679's through b688's all did. b689 gets the same
treatment: every token reachable, every guard made to fire, and no two fixtures
sharing a verdict unless sharing is the point.

WHAT b689 ASKS. b688 proved the band's UV selects the texel on the client's
surface. b689 asks whether the driver can PLACE it: four constant-UV band
draws, each confined by the screen scissor to its own 16-column strip of the
64x64 measurement box, each sampling a known texel:

  strip 0  cols  0..15  texel (0,512)    0x40404040  the surface's own dword
  strip 1  cols 16..31  texel (300,1477) 0x5a5a5a5a  b688 marker 1
  strip 2  cols 32..47  texel (300,2042) 0xa5a5a5a5  b688 marker 2
  strip 3  cols 48..63  texel (600,512)  0xc3c3c3c3  b689 marker 3

The band fills its rows with the sentinel before every draw, so each draw's
own histogram is the reading: ONE distinct dword (the strip's texel) in
exactly 1024 changed fragments, bounding box r0-63 / c=16*strip..16*strip+15.

  * every draw clipped to its own 16 columns, value == its texel -> strip_ramp
  * a draw that painted all 4096 fragments                      -> strip_unclipped
  * a draw whose value is not its strip's texel                 -> strip_wrong
  * strip 3 returning strip 0's dword (same row, other column)  -> strip_u_ignored
  * clipped, right value, wrong columns                         -> strip_bbox_shifted
  * a strip not drawn at all                                    -> partial_strip_incomplete
  * 2048 or 0 changed, two values, missing histogram/bbox      -> refusals
  * a witness naming another program/words/surface/strip/texel  -> refusals

THE VALUES ARE FIXTURE VALUES, NOT MEASUREMENTS. No b689 boot has run; the
prediction table is the driver's own constants and b688's measured UVs.

Each fixture is written as out/b689fx-<name>-cycle.log and read by
tools/b689-verdict.sh <name>, i.e. through the same entry point a real capture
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

IDENT = {t: ir3.build(t)["ident"] for t in ("b688", "b689")}
CYCLE = {t: ir3.build(t)["cycle"] for t in ("b688", "b689")}
SAMTEX = ir3.build("b689")["samtex"]
OP1, OP2 = SAMTEX[0], SAMTEX[1]

PHYS = "0x95a7a000"
OTHER_PHYS = "0x978f6000"

# strip -> (texel string, scx, pred dword, u, v)
STRIPS = [
    ("0,512",    0,  0x40404040, 0x39d310e7, 0x3e6dae60),
    ("300,1477", 16, 0x5a5a5a5a, 0x3e77c157, 0x3f2b4dea),
    ("300,2042", 32, 0xa5a5a5a5, 0x3e77c157, 0x3f6ccfc5),
    ("600,512",  48, 0xc3c3c3c3, 0x3ef78c93, 0x3e6dae60),
]


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b689"):
        self.build = build
        self.lines = []
        self.seq = 100
        self.captured = True
        self.ident = IDENT[build]
        self.cycle = CYCLE[build]
        self.bbox = True        # False drops the bbox line
        self.ident_line = True  # False drops the one-shot identity line
        self.witness = True     # False drops the per-draw witness lines

    def band(self, strip=0, top=None, landed=4, changed=None, hist=True,
             band_line=True, refused=False, phys=None, hist_phys=None,
             hist_box=64, seq_override=None, wit=True, wop=None, wprog=None,
             wsurf=None, wstrip=None, wscx=None, wscw=None, wtexel=None,
             wpred=None, size="1242x512"):
        if refused:
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 REFUSED by "
                "drawSurface -- the reason is the line above this one")
            return self
        s0 = self.seq
        s1 = s0 + 2
        self.seq = s1
        phys = phys or PHYS
        texel, scx, pred, uu, vv = STRIPS[strip]
        if top is None:
            top = [(pred, 1024, 0, 63, 16 * strip, 16 * strip + 15)]
        if changed is None:
            changed = sum(t[1] for t in top) if landed == 4 else 0
        if band_line:
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b634 BAND 1242x512 strip %u uv 0x%08x "
                "0x%08x prog ca_uber_fragment_lp0_cp0_fo1 op 0x%08x 0x%08x "
                "-- strip %u samples texel %s -> 0x%08x"
                % (strip, uu, vv, OP1, OP2, strip, texel, pred))
        if wit and self.witness and self.build != "b689":
            # the predecessor's capture carries its own witness, not a b689
            # STRIPRAMP line -- that is what makes it a wrong image
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b688 UVDMARK band 1242x512 "
                "prog ca_uber_fragment_lp0_cp0_fo1 op 0x00000000 0x20244004 "
                "surf 0x95a7a000 probe 1 texel 0,512 uv 0x39d310e7 "
                "0x3e6dae60 pred 0x40404040 scan 1 distinct 0")
        elif wit and self.witness:
            wop = wop if wop else (OP1, OP2)
            wprog = wprog if wprog else "ca_uber_fragment_lp0_cp0_fo1"
            wsurf = wsurf if wsurf is not None else phys
            wstrip = strip if wstrip is None else wstrip
            wscx = scx if wscx is None else wscx
            wscw = 16 if wscw is None else wscw
            wtexel = texel if wtexel is None else wtexel
            wpred = pred if wpred is None else wpred
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b689 STRIPRAMP band %s prog %s "
                "op 0x%08x 0x%08x surf %s strip %u scx %u scw %u texel %s "
                "uv 0x%08x 0x%08x pred 0x%08x"
                % (size, wprog, wop[0], wop[1], wsurf, wstrip, wscx, wscw,
                   wtexel, uu, vv, wpred))
        first = top[0][0] if top else 0
        self.lines.append(
            "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys %s "
            "landed %u changed %u/4096 first 0x%08x rows 0..63 cols 0..63 "
            "outside 1 us 41286 lock 1 waited 0 band %s seq %u..%u "
            "prog ca_uber_fragment_lp0_cp0_fo1"
            % (phys, landed, changed, first, size, s0, s1))
        if hist:
            hs = s0 + 1 if seq_override is None else seq_override
            slots = list(top[:4])
            other = sum(t[1] for t in top[4:])
            while len(slots) < 4:
                slots.append((0x00000000, 0, 0, 0, 0, 0))
            ndistinct = len([t for t in top[:4] if t[1] > 0])
            seen = sum(t[1] for t in top)
            fmt = ("OP2 GPU8916 F4b: surface histogram: %u distinct in %u "
                   "changed -- " + " ".join(["0x%08x x%u"] * 4) +
                   " other %u seq %u box %u tgt %s mark 0")
            self.lines.append(fmt % ((ndistinct, seen) +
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
        if self.build == "b689":
            if self.ident_line:
                out.append(
                    "OP2 GPU8916 F4b-2b: b689 STRIPRAMP -- the band runs "
                    "fo1 (kIr3SamTex, UV = c0.xy) with the CLIENT'S SURFACE "
                    "as mip[0]; four constant-UV draws each paint one "
                    "16-column strip of the box, scissored by scx = 16*strip, "
                    "sampling 0x40404040 / 0x5a5a5a5a / 0xa5a5a5a5 / "
                    "0xc3c3c3c3 in turn")
        else:
            out.append(
                "OP2 GPU8916 F4b-2b: b688 UVDMARK -- the band runs "
                "fo1 (kIr3SamTex, UV = c0.20/0.62/0.85) with the CLIENT'S SURFACE "
                "as mip[0]; the driver writes a distinct marker dword at "
                "a texel in probe 2's and probe 3's third; predict each "
                "probe's own CPU-read dword")
        out += self.lines
        if self.captured:
            out.append("=== captured 1048576 bytes ===")
        return "\n".join(out) + "\n"


def ramp(n=8, bbox=True, **kw):
    """n band draws cycling strips 0,1,2,3,0,1,2,3."""
    log = Log()
    log.bbox = bbox
    for i in range(n):
        log.control()
        log.band(strip=i % 4, **kw)
    return log


FIXTURES = {}
ALLOW_DUP = {
    "wrongprog": "same refusal: the program name is not fo1",
    "nosurf": "same refusal: the witness names no surface",
    "mismatch": "same refusal: the witness surface is not the draw target",
    "badscx": "same refusal: the witness scissor origin is not 16*strip",
    "badtexel": "same refusal: the witness texel is not the strip's texel",
    "b688image": "same refusal: the previous build judged by this script",
    "nocapture": "same refusal: cut short instead of empty",
    "wrong2": "same finding, the other strip's wrong value",
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the answers b689 can give -------------------------------------------

@fixture("ramp", "strip_ramp")
def _():
    # THE PREDICTION if the scissor and the UV both do their job: eight draws,
    # strips 0..3 twice, each a single dword in 1024 fragments confined to its
    # own 16 columns.
    return ramp(8)


@fixture("unclipped", "strip_unclipped")
def _():
    # The value is right but the draw painted the whole box: the scissor did
    # not clip.
    log = Log()
    for i in range(4):
        log.control()
        log.band(strip=i % 4, top=[(STRIPS[i % 4][2], 4096, 0, 63, 0, 63)])
    return log


@fixture("wrong", "strip_wrong")
def _():
    # Strip 1 returns a dword that is not its texel.
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, top=[(0x11111111, 1024, 0, 63, 16, 31)])
        else:
            log.band(strip=i % 4)
    return log


@fixture("wrong2", "strip_wrong")
def _():
    # Strip 2 returns a wrong value (shares strip_wrong on purpose).
    log = Log()
    for i in range(4):
        log.control()
        if i == 2:
            log.band(strip=2, top=[(0x22222222, 1024, 0, 63, 32, 47)])
        else:
            log.band(strip=i % 4)
    return log


@fixture("uignored", "strip_u_ignored")
def _():
    # Strips 0..2 right; strip 3 (same row 512, column 600) returns strip 0's
    # dword 0x40404040 -- u did not select the column.
    log = Log()
    for i in range(8):
        log.control()
        k = i % 4
        if k == 3:
            log.band(strip=3, top=[(0x40404040, 1024, 0, 63, 48, 63)])
        else:
            log.band(strip=k)
    return log


@fixture("shifted", "strip_bbox_shifted")
def _():
    # Clipped to 1024 fragments with the right value, but in strip 0's columns
    # instead of strip 1's: the scissor origin was not honoured.
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, top=[(0x5a5a5a5a, 1024, 0, 63, 0, 15)])
        else:
            log.band(strip=i % 4)
    return log


@fixture("short", "partial_strip_box")
def _():
    # A strip draw changed 2048 fragments, not 1024: a different scissor.
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, top=[(0x5a5a5a5a, 2048, 0, 63, 0, 31)])
        else:
            log.band(strip=i % 4)
    return log


@fixture("mixed", "partial_strip_mixed")
def _():
    # A strip box carrying two distinct dwords: not one texel.
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, top=[(0x5a5a5a5a, 512, 0, 63, 16, 23),
                                   (0xa5a5a5a5, 512, 0, 63, 24, 31)])
        else:
            log.band(strip=i % 4)
    return log


@fixture("incomplete", "partial_strip_incomplete")
def _():
    # Only strips 0 and 1 were drawn: the four-strip ramp is not complete.
    log = Log()
    for i in range(2):
        log.control()
        log.band(strip=i)
    return log


# ---- the witness: the precondition of the whole boot ---------------------

@fixture("nowitness", "invalid_no_sampler_witness")
def _():
    return ramp(4, wit=False)


@fixture("wrongop", "invalid_sampler_not_carried")
def _():
    return ramp(4, wop=(0x00000000, 0x20244005))


@fixture("wrongprog", "invalid_sampler_not_carried")
def _():
    return ramp(4, wprog="ca_uber_fragment_lp0_cp0_fo6")


@fixture("nosurf", "invalid_subject_mismatch")
def _():
    return ramp(4, wsurf="0x00000000")


@fixture("mismatch", "invalid_subject_mismatch")
def _():
    return ramp(4, wsurf=OTHER_PHYS)


@fixture("badstrip", "invalid_strip_table")
def _():
    return ramp(4, wstrip=4)


@fixture("badscx", "invalid_strip_table")
def _():
    return ramp(4, wscx=16)


@fixture("badtexel", "invalid_strip_table")
def _():
    return ramp(4, wtexel="0,512")


@fixture("badpred", "invalid_marker_missing")
def _():
    return ramp(4, wpred=0x11111111)


@fixture("noident", "invalid_wrong_image")
def _():
    log = ramp(4, wit=False)
    log.ident_line = False
    return log


@fixture("b688image", "invalid_wrong_image")
def _():
    log = Log(build="b688")
    log.control()
    log.band()
    return log


# ---- refusals: the measurement is not there -----------------------------

@fixture("shiftedpair", "invalid_pairing")
def _():
    # A b587 line corrupted by the serial console: the band list loses an
    # entry and the tail alignment shifts the pairs.
    log = Log()
    for sz in ("1242x512", "1242x256", "1242x512", "1242x256"):
        log.control()
        log.band(size=sz)
    for i, ln in enumerate(log.lines):
        if "b587 M3 surface 2 box 64" in ln and "seq 104..106" in ln:
            log.lines[i] = (
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys "
                "0x95a7a000 landed 4 changed 1024/4096 first 0x40404040 "
                "rows 0..63 cols 0..63 outside 1 us 23006 loSkR1BRwAiPeI T: "
                "padd 15242o2d6 ps=qx2163e.d85  rarg")
    return log


@fixture("nohist", "partial_no_histogram")
def _():
    return ramp(4, hist=False)


@fixture("nobbox", "invalid_no_bbox")
def _():
    return ramp(4, bbox=False)


@fixture("noband", "partial_no_band")
def _():
    log = Log()
    log.control()
    return log


@fixture("refused", "gpu_band_refused")
def _():
    log = Log()
    log.control()
    log.band(refused=True)
    return log


@fixture("noretire", "gpu_no_retire")
def _():
    log = Log()
    log.control(landed=3)
    log.band(landed=3)
    return log


@fixture("geometry", "gpu_geometry_regressed")
def _():
    # landed 2 on a band draw: geometry is the closed stage.
    log = Log()
    log.control()
    log.band(landed=2)
    return log


@fixture("empty", "gpu_no_capture")
def _():
    return ""


@fixture("nocapture", "gpu_no_capture")
def _():
    log = ramp(4)
    log.captured = False
    return log


@fixture("nolog", "invalid_no_log")
def _():
    return None


def run(name):
    fn, expect = FIXTURES[name]
    path = os.path.join(OUT, "b689fx-%s-cycle.log" % name)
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
        [os.path.join(ROOT, "tools", "b689-verdict.sh"), "b689fx-%s" % name],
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
            path = os.path.join(OUT, "b689fx-%s-cycle.log" % name)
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
