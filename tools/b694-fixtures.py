#!/usr/bin/env python3
"""b694-fixtures.py -- prove the b694 harness before spending a boot on it.

    tools/b694-fixtures.py            build the fixtures, run the verdict, report
    tools/b694-fixtures.py --keep     leave out/b694fx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite -- b679's through b693's all did. b694 gets the
same treatment: every token reachable, every guard made to fire, and no two
fixtures sharing a verdict unless sharing is the point.

WHAT b694 ASKS. b689/b690's strip sampler returned strip 1's texel for strips
2 and 3; b691-b693 showed the constant block was stale for draws 3 and 4 and
that the stale was keyed by ADDRESS (b693 rot_own: slots 512 + 128*strip).
b694 runs b690's stream -- fo1 (kIr3SamTex), the client's surface as mip[0],
the PERMUTED strip table, the 16-column scissor -- with the slot rotation.
The witness carries `off` = 512 + 128*strip; the verdict gates it.

  strip 0  cols  0..15  texel (300,2042) 0xa5a5a5a5  b688 marker 2
  strip 1  cols 16..31  texel (600,512)  0xc3c3c3c3  b690 marker 3
  strip 2  cols 32..47  texel (0,512)    0xd8d8d8d8  b690 marker 0
  strip 3  cols 48..63  texel (300,1477) 0x5a5a5a5a  b688 marker 1

  * all four strips == their pred                       -> strip_ramp
  * strips 0,1 right, strips 2,3 == strip 1's pred      -> strip_permute_positional
  * strips 2,3 right, strips 0,1 wrong                  -> strip_permute_texel
  * anything else                                        -> strip_wrong
  * a witness whose off is not 512 + 128*strip          -> invalid_block_offset
  * the b690 refusals (witness, surface, strip, texel)  -> same tokens
  * a b690 capture judged by this script                -> invalid_wrong_image

THE VALUES ARE FIXTURE VALUES, NOT MEASUREMENTS. The prediction table is the
driver's own constants and b688/b690's measured markers.

Each fixture is written as out/b694fx-<name>-cycle.log and read by
tools/b694-verdict.sh <name>, i.e. through the same entry point a real
capture uses.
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

IDENT = {t: ir3.build(t)["ident"] for t in ("b690", "b694")}
CYCLE = {t: ir3.build(t)["cycle"] for t in ("b690", "b694")}
SAMTEX = ir3.build("b694")["samtex"]
OP1, OP2 = SAMTEX[0], SAMTEX[1]

PHYS = "0x95a7a000"
OTHER_PHYS = "0x978f6000"

# b690's PERMUTED table: strip -> (texel string, scx, pred dword, u, v)
STRIPS = [
    ("300,2042", 0,  0xa5a5a5a5, 0x3e77c157, 0x3f6ccfc5),
    ("600,512",  16, 0xc3c3c3c3, 0x3ef78c93, 0x3e6dae60),
    ("0,512",    32, 0xd8d8d8d8, 0x39d310e7, 0x3e6dae60),
    ("300,1477", 48, 0x5a5a5a5a, 0x3e77c157, 0x3f2b4dea),
]


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b694"):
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
             wsurf=None, wstrip=None, woff=None, wscx=None, wscw=None,
             wtexel=None, wpred=None, size="1242x512"):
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
        if wit and self.witness and self.build != "b694":
            # the predecessor's capture carries its own witness, not a b694
            # ROTATE line -- that is what makes it a wrong image
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b690 PERMUTE band 1242x512 "
                "prog ca_uber_fragment_lp0_cp0_fo1 op 0x00000000 0x20244004 "
                "surf 0x95a7a000 strip 0 scx 0 scw 16 texel 300,2042 "
                "uv 0x3e77c157 0x3f6ccfc5 pred 0xa5a5a5a5")
        elif wit and self.witness:
            wop = wop if wop else (OP1, OP2)
            wprog = wprog if wprog else "ca_uber_fragment_lp0_cp0_fo1"
            wsurf = wsurf if wsurf is not None else phys
            wstrip = strip if wstrip is None else wstrip
            woff = (512 + 128 * wstrip) if woff is None else woff
            wscx = scx if wscx is None else wscx
            wscw = 16 if wscw is None else wscw
            wtexel = texel if wtexel is None else wtexel
            wpred = pred if wpred is None else wpred
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b694 ROTATE band %s prog %s "
                "op 0x%08x 0x%08x surf %s strip %u off %u scx %u scw %u "
                "texel %s uv 0x%08x 0x%08x pred 0x%08x"
                % (size, wprog, wop[0], wop[1], wsurf, wstrip, woff, wscx,
                   wscw, wtexel, uu, vv, wpred))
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
        if self.build == "b694":
            if self.ident_line:
                out.append(
                    "OP2 GPU8916 F4b-2b: b694 ROTATE -- the band runs the "
                    "sampler (fo1, kIr3SamTex) on the client's surface with "
                    "b693's per-strip block slot (off = 512 + 128*strip): "
                    "every strip should sample its own texel")
        else:
            out.append(
                "OP2 GPU8916 F4b-2b: b690 PERMUTE -- the band runs "
                "fo1 (kIr3SamTex, UV = c0.xy) with the CLIENT'S SURFACE "
                "as mip[0]; four constant-UV draws each paint one "
                "16-column strip of the box, scissored by scx = 16*strip, "
                "sampling a PERMUTED strip table: strip 0 -> 0xa5a5a5a5, "
                "strip 1 -> 0xc3c3c3c3, strip 2 -> 0xd8d8d8d8, "
                "strip 3 -> 0x5a5a5a5a")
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
    "b690image": "same refusal: the previous build judged by this script",
    "badoff2": "same refusal: the block offset is not the strip's own slot",
    "nocapture": "same refusal: cut short instead of empty",
    "wrong2": "same finding: the positional shape but with the wrong value",
    "tailgarbled": "same finding: the positional shape, last band line garbled",
    "tailgarbled_ramp": "same finding: the full ramp, last band line garbled",
    "ambigpair": "same refusal: the band size cannot choose the alignment",
    "twoboot_ramp": "same finding: the complete ring ramp, second boot's incomplete run excluded",
    "twoboot_ring": "same finding: the incomplete ring run excluded, the live ramp judged",
    "twoboot_only": "same refusal: no single boot's run has all four strips",
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the answers b690 can give -------------------------------------------

@fixture("ramp", "strip_ramp")
def _():
    # THE PREDICTION if both position and texel are honoured: eight draws,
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


@fixture("positional", "strip_permute_positional")
def _():
    # H1: strips 0 and 1 read their own texels; strips 2 and 3 both return
    # 0xc3c3c3c3, strip 1's texel -- the b689 failure shape, moved.
    log = Log()
    for i in range(8):
        log.control()
        k = i % 4
        if k == 2:
            log.band(strip=2, top=[(0xc3c3c3c3, 1024, 0, 63, 32, 47)])
        elif k == 3:
            log.band(strip=3, top=[(0xc3c3c3c3, 1024, 0, 63, 48, 63)])
        else:
            log.band(strip=k)
    return log


@fixture("texel", "strip_permute_texel")
def _():
    # H2: strips 2 and 3 read their own texels; strips 0 and 1 (the two
    # texels that failed in b689) return a wrong value.
    log = Log()
    for i in range(8):
        log.control()
        k = i % 4
        if k == 0:
            log.band(strip=0, top=[(0x5a5a5a5a, 1024, 0, 63, 0, 15)])
        elif k == 1:
            log.band(strip=1, top=[(0x5a5a5a5a, 1024, 0, 63, 16, 31)])
        else:
            log.band(strip=k)
    return log


@fixture("wrong", "strip_wrong")
def _():
    # Strip 1 returns a dword that is not its texel and does not fit either
    # hypothesis.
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
    # The positional shape (strips 0,1 right; 2,3 wrong) but strip 2 returns
    # 0x11111111 instead of strip 1's texel: NOT strip_permute_positional.
    log = Log()
    for i in range(4):
        log.control()
        k = i % 4
        if k == 2:
            log.band(strip=2, top=[(0x11111111, 1024, 0, 63, 32, 47)])
        elif k == 3:
            log.band(strip=3, top=[(0xc3c3c3c3, 1024, 0, 63, 48, 63)])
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
            log.band(strip=1, top=[(0xc3c3c3c3, 1024, 0, 63, 0, 15)])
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
            log.band(strip=1, top=[(0xc3c3c3c3, 2048, 0, 63, 0, 31)])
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
            log.band(strip=1, top=[(0xc3c3c3c3, 512, 0, 63, 16, 23),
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


# ---- two boots in one capture (ramoops ring + live) -----------------------
#
# The capture can hold the previous boot's ramoops ring (a complete run on
# its own surface) followed by the live boot's run (its own surface, maybe
# only two draws). The surface address is the boot boundary: a run is the
# draws on one surface, and only a run with all four strips is a measurement.

@fixture("twoboot_ramp", "strip_ramp")
def _():
    # b694's own capture shape: boot 1's ring is a complete ramp on PHYS;
    # boot 2's live run drew only strips 0 and 1 on OTHER_PHYS, strip 0
    # sampling a zero texel. The incomplete second run must not turn the
    # complete first run into strip_wrong.
    log = Log()
    for i in range(8):
        log.control()
        log.band(strip=i % 4)
    for k, top in ((0, [(0x00000000, 1024, 0, 63, 0, 15)]), (1, None)):
        log.control()
        log.band(strip=k, phys=OTHER_PHYS, top=top)
    return log


@fixture("twoboot_ring", "strip_ramp")
def _():
    # The other way round: the ring holds the incomplete run (two draws on
    # OTHER_PHYS) and the live boot ran the complete ramp on PHYS.
    log = Log()
    for k, top in ((0, [(0x00000000, 1024, 0, 63, 0, 15)]), (1, None)):
        log.control()
        log.band(strip=k, phys=OTHER_PHYS, top=top)
    for i in range(8):
        log.control()
        log.band(strip=i % 4)
    return log


@fixture("twoboot_only", "partial_strip_incomplete")
def _():
    # Neither boot's run drew all four strips: strips 0,1 on one surface and
    # strips 0,1 on another. Two incomplete runs do not make a ramp.
    log = Log()
    for phys in (PHYS, OTHER_PHYS):
        for k in (0, 1):
            log.control()
            log.band(strip=k, phys=phys)
    return log


@fixture("twoboot_mix", "invalid_boot_mix")
def _():
    # Two COMPLETE runs on two surfaces: two boots' ramps in one capture,
    # and the script judges one boot's run -- it must refuse to pick.
    log = Log()
    for phys in (PHYS, OTHER_PHYS):
        for i in range(4):
            log.control()
            log.band(strip=i % 4, phys=phys)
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
    # b689's strip 0 texel: not b690's strip 0 texel (the table is permuted)
    return ramp(4, wtexel="0,512")


@fixture("badpred", "invalid_marker_missing")
def _():
    return ramp(4, wpred=0x11111111)


@fixture("noident", "invalid_wrong_image")
def _():
    log = ramp(4, wit=False)
    log.ident_line = False
    return log


@fixture("b690image", "invalid_wrong_image")
def _():
    log = Log(build="b690")
    log.control()
    log.band()
    return log


@fixture("badoff", "invalid_block_offset")
def _():
    # the block offset is not the strip's own slot (the pre-b693 shared 0)
    return ramp(4, woff=0)


@fixture("badoff2", "invalid_block_offset")
def _():
    # a neighbour's slot: strip 0 naming strip 1's offset
    return ramp(4, woff=640)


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



def garble_last_band(log):
    """Replace the last b587 line with the interleaved-console shape: it
    keeps the prefix and 'landed 4' but the fields are cut by another
    record, so the sed that builds BANDS cannot parse it."""
    for i in range(len(log.lines) - 1, -1, -1):
        if "b587 M3 surface 2 box 64" in log.lines[i]:
            log.lines[i] = (
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys "
                "0x95a7a000 landed 4 changed 1024/4096 first 0xffab12cd "
                "UoEs_F.TA6_ BoRs S4A.K6  c=uxs9d0 1e 0sl4=0x 9o0kf1fwaited 0 "
                "band 1> 4xx950 fef 290..2-2 pxo19 04_3b4r_frag e> txl105c7201fo1")
            return log
    return log


@fixture("tailgarbled", "strip_permute_positional")
def _():
    # b690's own capture shape: the LAST b587 line is garbled by an
    # interleaved console record (a logd abort), so the band list is one
    # short at the TAIL while the remaining sizes still match the witnesses
    # in order. The pairing must start-align, not end-align.
    log = Log()
    for i in range(8):
        log.control()
        k = i % 4
        sz = "1242x512" if k % 2 == 0 else "1242x256"
        if k == 2:
            log.band(strip=2, size=sz,
                     top=[(0xc3c3c3c3, 1024, 0, 63, 32, 47)])
        elif k == 3:
            log.band(strip=3, size=sz,
                     top=[(0xc3c3c3c3, 1024, 0, 63, 48, 63)])
        else:
            log.band(strip=k, size=sz)
    return garble_last_band(log)


@fixture("tailgarbled_ramp", "strip_ramp")
def _():
    # Same tail-garbled shape, all four strips reading their own texels: the
    # missing last band line must not turn a complete ramp into a refusal.
    log = Log()
    for i in range(8):
        log.control()
        k = i % 4
        sz = "1242x512" if k % 2 == 0 else "1242x256"
        log.band(strip=k, size=sz)
    return garble_last_band(log)


@fixture("ambigpair", "invalid_pairing")
def _():
    # Uniform band sizes and one band line missing: both the leading and the
    # trailing drop leave every size matching, so the pairing is ambiguous
    # and must refuse rather than guess.
    log = Log()
    for i in range(4):
        log.control()
        log.band(strip=i % 4)
    return garble_last_band(log)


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
    path = os.path.join(OUT, "b694fx-%s-cycle.log" % name)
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
        [os.path.join(ROOT, "tools", "b694-verdict.sh"), "b694fx-%s" % name],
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
            path = os.path.join(OUT, "b694fx-%s-cycle.log" % name)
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
