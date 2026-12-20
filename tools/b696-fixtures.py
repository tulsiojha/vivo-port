#!/usr/bin/env python3
"""b696-fixtures.py -- prove the b696 harness before spending a boot on it.

    tools/b696-fixtures.py            build the fixtures, run the verdict, report
    tools/b696-fixtures.py --keep     leave out/b696fx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite. b696 gets the same treatment: every token
reachable, every guard made to fire, and no two fixtures sharing a verdict
unless sharing is the point.

WHAT b696 ADDS THAT CAN GO WRONG.

Two changes on top of b695's stream (fo6/fo7/fo8/fo11, hlsq1 0x02040100, clip
0x018b0000, hlsq3 0x3f3f3f3f, footprint VS 2 / FS 4):

  1. THE PER-ROW HISTOGRAM (read-only instrument). For every non-modal slot
     the driver prints `surface rows seq N slot 0xD -- <128 hex>`, the same
     for `cols`, and `surface par seq N slot 0xD -- ee A eo B oe C oo D`.
     A judged minority slot without those lines is `invalid_no_rowhist`; a
     map whose sums disagree with the histogram count is
     `invalid_rowhist_mismatch`; minority slots that disagree on the shape
     class are `partial_shape_mixed`.
  2. THE READ-ORDER PROBE. fo14 replaces fo11 in the cycle: slot 0 writes
     R <- r1.x, slot 1 G <- r3.x, slot 2 B <- r1.x (marker 0xc0). Its
     majority is the band stream's 0xc0404040 or the arm-128 sweep stream's
     0xc0800000. The minority is classified relative to the majority:
     R rails -> slot, B rails -> channel, both -> both, none -> none.
     fo6 is the same-boot reference and must reproduce b695's reading.

THE BASELINE IS THE PREDICTION, NOT A MEASUREMENT. fo6 carries b695's
3-valued box (majority 0x40404040, minorities 0x40404000 x112 and
0x404040ff x144) and fo14 the slot-mirror (majority 0xc0404040, minorities
0xc0004040 x112 and 0xc0ff4040 x144) with a lattice map (9 rows x 16 cols,
the exact 144/112 split b695 measured). `slot_lattice` therefore asserts
`pass_order_slot_shape_lattice` -- what the boot will be judged against.

Each fixture is written as out/b696fx-<name>-cycle.log and read by
tools/b696-verdict.sh <name>, i.e. through the same entry point a real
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

PROG = {p["name"]: p for p in ir3.PROGS}
MARK = {n: p["marker"] for n, p in PROG.items()}
READS = {n: (p["reads"][0][0], p["reads"][1][0], p["reads"][2][0])
         for n, p in PROG.items()}
CAT = {n: p.get("cat", 2) for n, p in PROG.items()}
TAGS = ("b695", "b696")
IDENT = {t: ir3.build(t)["ident"] for t in TAGS}
CYCLE = {t: ir3.build(t)["cycle"] for t in TAGS}
B6 = ir3.build("b696")
CLIP = B6["clip"]
H3 = B6["hlsq3"]
H1 = B6["hlsq1"]
FSP = B6["fsfp"]
VSP = B6["vsfp"]
WPROG = "ca_uber_fragment_lp0_cp0_fo6"   # what kOp2FsProgs[].name holds

PHYS = "0x95a6c000"
OTHER_PHYS = "0x978f6000"
FULL = (0, 63, 0, 63)


def dword(prog, b=0x40, g=0x40, r=0x40):
    return ((MARK[prog] << 24) | ((r & 0xFF) << 16) |
            ((g & 0xFF) << 8) | (b & 0xFF))


# ---- the per-row map -------------------------------------------------------
#
# Each class is generated as an actual set of (row, col) cells, so the row
# marginal, the column marginal and the four parity counts are consistent
# with one another and with the slot's count.  The verdict's "concentrated"
# rule is nz*2 <= 64 AND max*64 >= 2*total, evaluated on box 64:
#
#   lattice  9 rows x 16 cols  (144/112 -> 9x16 or 7x16): both concentrated
#   rowband  9 rows, 64 cols   (rows concentrated, columns not)
#   colband  64 rows, 9 cols   (columns concentrated, rows not)
#   uniform  64 rows, 64 cols  (neither; max bin 3 -> 192 < 2*total)

def shape_cells(cls, cnt):
    if cls == "lattice":
        for i in range(cnt):
            yield (4 + (i // 16) % 9, i % 16)
    elif cls == "rowband":
        for i in range(cnt):
            yield (4 + (i % 9), i % 64)
    elif cls == "colband":
        for i in range(cnt):
            yield (i % 64, 4 + (i % 9))
    elif cls == "uniform":
        for i in range(cnt):
            yield (i % 64, (i * 7) % 64)
    else:
        raise ValueError("unknown shape class %r" % (cls,))


def shape_lines(cls, cnt):
    rb = [0] * 64
    cb = [0] * 64
    par = [0, 0, 0, 0]
    for r, c in shape_cells(cls, cnt):
        rb[r] += 1
        cb[c] += 1
        par[((r & 1) << 1) | (c & 1)] += 1
    rows = "".join("%02x" % v for v in rb)
    cols = "".join("%02x" % v for v in cb)
    assert sum(rb) == cnt and sum(cb) == cnt and sum(par) == cnt
    return rows, cols, tuple(par)


# ---- the baseline world ----------------------------------------------------

# b695's measured fo6 box (out/b695-cycle.log): majority 0x40404040, two
# minorities with B at a rail (0x00 x112, 0xff x144).
def fo6_box(cls="lattice"):
    return [
        (dword("fo6"), 3840) + FULL,
        (dword("fo6", b=0x00), 112) + FULL + (cls,),
        (dword("fo6", b=0xff), 144) + FULL + (cls,),
    ]


FO6_BOX = fo6_box()


def fo14_box(maj=0xc0404040,
             mins=((0xc0004040, 112, "lattice"), (0xc0ff4040, 144, "lattice")),
             majc=None):
    if majc is None:
        majc = 4096 - sum(m[1] for m in mins)
    out = [(maj, majc) + FULL]
    for dw, cnt, cls in mins:
        out.append((dw, cnt) + FULL + (cls,))
    return out


BASE = {
    "fo6": FO6_BOX,
    "fo7": [(dword("fo7"), 4096) + FULL],
    "fo8": [(dword("fo8"), 4096) + FULL],
    "fo11": [
        (dword("fo11"), 3840) + FULL,
        (dword("fo11", b=0x00), 112) + FULL + ("lattice",),
        (dword("fo11", b=0xff), 144) + FULL + ("lattice",),
    ],
    "fo14": fo14_box(),
}


def modal_index(top):
    mi = 0
    mv = -1
    for i, t in enumerate(top[:4]):
        if t[1] > mv:
            mv = t[1]
            mi = i
    return mi


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b696"):
        self.build = build
        self.lines = []
        self.seq = 100
        self.captured = True
        self.ident = IDENT[build]
        self.cycle = CYCLE[build]
        self.bbox = True
        self.witness = "full"   # full | ident | garbled | wrong | wrongfp | wrongprog | none
        self.inherit = False
        self.ident_line = True
        self.rowhist = True

    def band(self, prog, top, landed=4, hist=True, enc=None, band_line=True,
             cat=None, refused=False, phys=None, hist_phys=None,
             hist_box=64, seq_override=None, rowhist=None, corrupt=None,
             short=None):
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
            c = cat if cat else (CAT[prog],) * 3
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b674 BAND 1242x512 prog "
                "ca_uber_fragment_lp0_cp0_%s cat %d%d%d src 0x%08x 0x%08x "
                "0x%08x -> B r%d.x G r%d.x R r%d.x -- no texel predicted; "
                "fields decoded from the words"
                % (prog, c[0], c[1], c[2], 0x00000004, 0x0000000c, 0x00000004,
                   rb, rg, rr))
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
            slots = [tuple(t[:6]) for t in top[:4]]
            other = sum(t[1] for t in top[4:])
            while len(slots) < 4:
                slots.append((0, 0, 0, 0, 0, 0))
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
                self.lines.append(bfmt % ((hs,) + tuple(v for sl in slots
                                                        for v in sl)))
            rh_on = self.rowhist if rowhist is None else rowhist
            if rh_on:
                mi = modal_index(top)
                for i, t in enumerate(top[:4]):
                    if i == mi or t[1] == 0:
                        continue
                    dw, cnt = t[0], t[1]
                    cls = t[6] if len(t) > 6 else "lattice"
                    rh, ch, par = shape_lines(cls, cnt)
                    if corrupt is not None and dw == corrupt:
                        rh = "%02x" % ((int(rh[:2], 16) + 1) & 0xFF) + rh[2:]
                    if short is not None and dw == short:
                        ch = ch[:100]
                    self.lines.append(
                        "OP2 GPU8916 F4b: surface rows seq %u slot 0x%08x -- %s"
                        % (hs, dw, rh))
                    self.lines.append(
                        "OP2 GPU8916 F4b: surface cols seq %u slot 0x%08x -- %s"
                        % (hs, dw, ch))
                    self.lines.append(
                        "OP2 GPU8916 F4b: surface par seq %u slot 0x%08x -- "
                        "ee %u eo %u oe %u oo %u"
                        % (hs, dw, par[0], par[1], par[2], par[3]))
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
        if self.build == "b696":
            if self.inherit:
                out.append(IDENT["b695"])
            if self.ident_line:
                out.append(self.ident + " -- the band runs fo6/fo7/fo8/fo14: "
                           "fo11's two r1.x reads in swapped slots (R first, "
                           "B last) with b695's footprint (VS 2, FS 4) and "
                           "stream")
            if self.witness == "full":
                out.append(
                    "OP2 GPU8916 F4b-2d: b696 ORDER band 1242x512 prog %s "
                    "hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x "
                    "hlsq3 0x%08x fsfp %u vsfp %u"
                    % (WPROG, H1, CLIP, H3, FSP, VSP))
            elif self.witness == "ident":
                out.append("OP2 GPU8916 F4b-2d: b696 ORDER -- the band runs "
                           "fo6/fo7/fo8/fo14")
            elif self.witness == "garbled":
                out.append(
                    "OP2 GPU8916 F4b-2d: b696 ORDER band 1242x512 prog %s "
                    "hlsq1 0x%08x (fields dropped)" % (WPROG, H1))
            elif self.witness == "wrong":
                out.append(
                    "OP2 GPU8916 F4b-2d: b696 ORDER band 1242x512 prog %s "
                    "hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x018b1000 "
                    "hlsq3 0x%08x fsfp %u vsfp %u" % (WPROG, H1, H3, FSP, VSP))
            elif self.witness == "wrongfp":
                out.append(
                    "OP2 GPU8916 F4b-2d: b696 ORDER band 1242x512 prog %s "
                    "hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x "
                    "hlsq3 0x%08x fsfp 1 vsfp 1" % (WPROG, H1, CLIP, H3))
            elif self.witness == "wrongprog":
                out.append(
                    "OP2 GPU8916 F4b-2d: b696 ORDER band 1242x512 prog "
                    "ca_uber_fragment_lp0_cp0_fo11 hlsq1 0x%08x "
                    "XY 4->r1.x ZW 2->r0.z clip 0x%08x hlsq3 0x%08x "
                    "fsfp %u vsfp %u" % (H1, CLIP, H3, FSP, VSP))
        else:
            out.append(self.ident + " -- the band runs b684's fo6/fo7/fo8/fo11 "
                       "probe with fd3's register footprint: VS "
                       "FULLREGFOOTPRINT 2, FS 4 (was 1 and 1)")
        out += self.lines
        if self.captured:
            out.append("=== captured 1048576 bytes ===")
        return "\n".join(out) + "\n"


def world(cycles=1, bbox=True, **over):
    log = Log()
    log.bbox = bbox
    for _ in range(cycles):
        for p in log.cycle:
            log.control()
            log.band(p, over.get(p, BASE[p]))
    return log


FIXTURES = {}
ALLOW_DUP = {
    "sweep": "same finding, the arm-128 sweep stream's registers (majority 0xc0800000)",
    "notjudged": "same finding, fo7/fo8 carry a minority and no map and are not judged",
    "inherited": "same finding, log also carries the predecessor's identity",
    "witnessident": "same finding, identity carried by the per-draw witness",
    "garbled": "same refusal: the witness is present but unparseable instead of absent",
    "wrongfp": "same refusal: the footprint did not move instead of the stream",
    "wrongprog": "same refusal: the witness names a program outside the cycle",
    "b695image": "same refusal: an earlier build instead of no identity at all",
    "misattributed": "same fault",
    "nocapture": "same refusal: cut short instead of empty",
    "flatbox": "same refusal: flat boxes have no minority to map instead of a missing map",
    "rowhistshort": "same refusal: the map is truncated instead of summing wrong",
    "ref_flat": "same refusal: fo6 flat instead of a minority off the B rail",
    "order_other": "same refusal: a non-rail minority instead of an unexpected majority",
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the answers b696 can give --------------------------------------------

@fixture("slot_lattice", "pass_order_slot_shape_lattice")
def _():
    # THE PREDICTION: the rail follows the INSTRUCTION SLOT (fo14's slot-0
    # r1.x -> R rails), and the minority is a lattice (9 rows x 16 cols).
    return world()


@fixture("channel_lattice", "pass_order_channel_shape_lattice")
def _():
    # The rail follows the CHANNEL B: the mirror of b695's fo11 reading.
    return world(fo14=fo14_box(mins=((0xc0404000, 112, "lattice"),
                                     (0xc04040ff, 144, "lattice"))))


@fixture("both_lattice", "pass_order_both_shape_lattice")
def _():
    # Both r1.x reads rail: r1.x itself differs in those fragments.
    return world(fo14=fo14_box(mins=((0xc0004000, 112, "lattice"),
                                     (0xc0ff40ff, 144, "lattice"))))


@fixture("none_lattice", "pass_order_none_shape_lattice")
def _():
    # fo14 flat at its majority: moving the r1.x reads' slots removed the
    # minority.  fo6 still carries b695's box, so the map still exists.
    return world(fo14=[(0xc0404040, 4096) + FULL])


@fixture("slot_rowband", "pass_order_slot_shape_rowband")
def _():
    # The shape class is ONE statement about the boot's whole minority
    # population: every judged slot (fo6's and fo14's) must agree on it, so
    # the non-lattice fixtures move fo6's map too.
    return world(fo6=fo6_box("rowband"),
                 fo14=fo14_box(mins=((0xc0004040, 112, "rowband"),
                                     (0xc0ff4040, 144, "rowband"))))


@fixture("slot_colband", "pass_order_slot_shape_colband")
def _():
    return world(fo6=fo6_box("colband"),
                 fo14=fo14_box(mins=((0xc0004040, 112, "colband"),
                                     (0xc0ff4040, 144, "colband"))))


@fixture("slot_uniform", "pass_order_slot_shape_uniform")
def _():
    return world(fo6=fo6_box("uniform"),
                 fo14=fo14_box(mins=((0xc0004040, 112, "uniform"),
                                     (0xc0ff4040, 144, "uniform"))))


@fixture("sweep", "pass_order_slot_shape_lattice")
def _():
    # The arm-128 sweep stream (b695 measured its registers 0/0/623): fo6
    # majority 0x40800000 + B-rail minority 0x408000ff; fo14 majority
    # 0xc0800000 + R-rail minority 0xc0000000.
    return world(
        fo6=[(0x40800000, 3952) + FULL,
             (0x408000ff, 144) + FULL + ("lattice",)],
        fo14=[(0xc0800000, 3952) + FULL,
              (0xc0000000, 144) + FULL + ("lattice",)])


@fixture("notjudged", "pass_order_slot_shape_lattice")
def _():
    # fo7/fo8 carry a minority with NO rows/cols/par lines: not judged, so
    # neither classified nor required.
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo7":
            log.band(p, [(dword("fo7"), 3933) + FULL,
                         (dword("fo7", b=0xff), 163) + FULL + ("uniform",)],
                     rowhist=False)
        elif p == "fo8":
            log.band(p, [(dword("fo8"), 3996) + FULL,
                         (dword("fo8", r=0x00), 100) + FULL + ("uniform",)],
                     rowhist=False)
        else:
            log.band(p, BASE[p])
    return log


# ---- the witness: the precondition of the whole boot ---------------------

@fixture("nowitness", "invalid_no_order_witness")
def _():
    log = world()
    log.witness = "ident"
    return log


@fixture("garbled", "invalid_no_order_witness")
def _():
    log = world()
    log.witness = "garbled"
    return log


@fixture("witnesswrong", "invalid_order_not_carried")
def _():
    log = world()
    log.witness = "wrong"
    return log


@fixture("wrongfp", "invalid_order_not_carried")
def _():
    log = world()
    log.witness = "wrongfp"
    return log


@fixture("wrongprog", "invalid_order_not_carried")
def _():
    log = world()
    log.witness = "wrongprog"
    return log


@fixture("inherited", "pass_order_slot_shape_lattice")
def _():
    log = world()
    log.inherit = True
    return log


@fixture("witnessident", "pass_order_slot_shape_lattice")
def _():
    log = world()
    log.ident_line = False
    return log


@fixture("noident", "invalid_wrong_image")
def _():
    log = world()
    log.ident_line = False
    log.witness = "none"
    return log


@fixture("b695image", "invalid_wrong_image")
def _():
    log = Log(build="b695")
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p])
    return log


# ---- refusals: the measurement is not there -----------------------------

@fixture("nobbox", "invalid_no_bbox")
def _():
    return world(bbox=False)


@fixture("wrongtarget", "invalid_misattributed")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist_phys=OTHER_PHYS if p == "fo14" else None)
    return log


@fixture("misattributed", "invalid_misattributed")
def _():
    log = world()
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed -- "
        "0xc0404040 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "seq 999 box 64 tgt 0x95a6c000 mark 1")
    log.lines.append(
        "OP2 GPU8916 F4b: surface bbox seq 999 -- 0xc0404040/4096/r0-63/c0-63 "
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
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=(p != "fo14"))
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
            log.band(p, [(dword("fo6"), 4000) + FULL,
                         (0xFF404040, 96) + FULL + ("lattice",)])
        else:
            log.band(p, BASE[p])
    return log


@fixture("dupmarker", "invalid_duplicate_marker")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, [(dword("fo6"), 4096) + FULL] if p == "fo14" else BASE[p])
    return log


# ---- the per-row map -----------------------------------------------------

@fixture("norowhist", "invalid_no_rowhist")
def _():
    log = Log()
    log.rowhist = False
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p])
    return log


@fixture("flatbox", "invalid_no_rowhist")
def _():
    return world(fo6=[(dword("fo6"), 4096) + FULL],
                 fo14=[(0xc0404040, 4096) + FULL])


@fixture("rowhistmismatch", "invalid_rowhist_mismatch")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], corrupt=0x40404000 if p == "fo6" else None)
    return log


@fixture("rowhistshort", "invalid_rowhist_mismatch")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], short=0x40404000 if p == "fo6" else None)
    return log


@fixture("shape_mixed", "partial_shape_mixed")
def _():
    return world(fo14=fo14_box(mins=((0xc0004040, 112, "rowband"),
                                     (0xc0ff4040, 144, "lattice"))))


# ---- the reference and the read order ------------------------------------

@fixture("ref_changed", "partial_reference_changed")
def _():
    # fo6's minority is on R instead of B: the reference moved.
    return world(fo6=[(dword("fo6"), 3840) + FULL,
                      (dword("fo6", r=0x00), 112) + FULL + ("lattice",),
                      (dword("fo6", r=0xff), 144) + FULL + ("lattice",)])


@fixture("ref_flat", "partial_reference_changed")
def _():
    return world(fo6=[(dword("fo6"), 4096) + FULL])


@fixture("order_unexpected_majority", "partial_order_unexpected")
def _():
    return world(fo14=[(0xc0404000, 4096) + FULL])


@fixture("order_other", "partial_order_unexpected")
def _():
    return world(fo14=fo14_box(mins=((0xc0000000, 144, "lattice"),),
                               majc=3952))


@fixture("order_inconsistent", "partial_order_inconsistent")
def _():
    return world(fo14=fo14_box(mins=((0xc0004040, 112, "lattice"),
                                     (0xc04040ff, 144, "lattice"))))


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
    log = world()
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
    path = os.path.join(OUT, "b696fx-%s-cycle.log" % name)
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
        [os.path.join(ROOT, "tools", "b696-verdict.sh"), "b696fx-%s" % name],
        capture_output=True, text=True)
    lines = [l for l in res.stdout.splitlines() if l.startswith("VERDICT:")]
    tokens = [l.split()[1] for l in lines]
    return tokens, expect, res.stdout.strip()


def main(argv):
    keep = "--keep" in argv
    print("%-24s %-6s %-38s %s" % ("FIXTURE", "LINES", "VERDICT", "EXPECTED"))
    print("-" * 110)
    fail = 0
    seen = {}
    for name in FIXTURES:
        tokens, expect, raw = run(name)
        if len(tokens) != 1:
            print("%-24s %-6d %-38s %s" % (name, len(tokens),
                                           ",".join(tokens) or "NONE", expect))
            print("   !! NOT EXCLUSIVE -- %d verdict lines" % len(tokens))
            fail += 1
            continue
        tok = tokens[0]
        ok = (tok == expect)
        print("%-24s %-6d %-38s %s%s" % (name, 1, tok, expect,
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
            path = os.path.join(OUT, "b696fx-%s-cycle.log" % name)
            if os.path.exists(path):
                os.remove(path)
    print("-" * 110)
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
