#!/usr/bin/env python3
"""b701-fixtures.py -- prove the b701 harness before spending a boot on it.

    tools/b701-fixtures.py            build the fixtures, run the verdict, report
    tools/b701-fixtures.py --keep     leave out/b701fx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite. b701 gets the same treatment: every token
reachable, every guard made to fire, and no two fixtures sharing a verdict
unless sharing is the point.

WHAT b701 ADDS THAT CAN GO WRONG.

b700 (docs/11 7.273) measured mechanism A: the slot read returns the previous
draw's output.  But fo19 wrote B = G = R = 0x00, so b700 cannot separate
"G/R follow the previous draw's G/R" from "G/R follow the previous draw's B".
b701 replaces fo19 (slot 3, 1242x256) with fo20, the distinct-channel probe:
B <- c0.x (1/1242 -> 0x00), G <- 0.5 (0x80), R <- 0.75 (0xbf), marker 0x58.
It is the last draw before the next pass's fo6, so the reference state
answers the question:

  1. fo20, THE DISTINCT-CHANNEL PROBE: majority 0x58bf8000 (B 0x00, G 0x80,
     R 0xbf), marker 0x58.  Flat -> constd_flat; a single-channel rail
     minority -> constd_rail; anything else is partial_constd_unexpected.
  2. THE REFERENCE STATE: fo6/fo7 majority 0x40bf8000 / 0x60bf8000 ->
     ref_same (per-channel read, hypothesis S); 0x40000000 / 0x60000000 ->
     ref_prevb (G/R follow the previous B, hypothesis B).  A disagreement or
     another state is partial_reference_changed.
  3. fo18, THE CONSTANT-B PROBE: unchanged from b699 -- B <- mov 0.6
     (0x99), marker 0x50; its G/R bytes are the reference reads and move
     with the reference state.
  4. THE MAP EQUALITY: fo18's minority rows/cols/par must equal fo6's;
     fo20's must equal fo7's; a difference is a finding (`map_differs`),
     not a refusal.

THE BASELINE IS THE PREDICTION, NOT A MEASUREMENT.  The baseline puts the
references in the per-channel (same) state: fo6 is 0x40bf8000 x3952 plus
0x40bf80ff x144 and fo7 is 0x60bf8000 x3943 plus 0x60bf80ff x153; fo18 is
0x50bf8099 and fo20 is flat 0x58bf8000.  It asserts
pass_distinct_flat_ref_same_map_na.  The `prevb` baseline puts the
references in the 0x40000000/0x60000000 state and asserts
pass_distinct_flat_ref_prevb_map_na.

Each fixture is written as out/b701fx-<name>-cycle.log and read by
tools/b701-verdict.sh <name>, i.e. through the same entry point a real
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


def _reads(p):
    out = []
    for i in range(3):
        r = p["reads"][i]
        out.append(r[0] if r else None)
    return tuple(out)


READS = {n: _reads(p) for n, p in PROG.items()}
CAT = {n: p.get("cat", 2) for n, p in PROG.items()}
SWAP = {n: p.get("swap", 0) for n, p in PROG.items()}
HEIGHT = {"fo6": 512, "fo7": 256, "fo18": 512, "fo20": 256}
TAGS = ("b696", "b701")
IDENT = {t: ir3.build(t)["ident"] for t in TAGS}
CYCLE = {t: ir3.build(t)["cycle"] for t in TAGS}
B7 = ir3.build("b701")
CLIP = B7["clip"]
H3 = B7["hlsq3"]
H1 = B7["hlsq1"]
FSP = B7["fsfp"]
VSP = B7["vsfp"]
FULL = (0, 63, 0, 63)

W18 = ["0x%08x" % w for w in ir3.program(PROG["fo18"])]
W20 = ["0x%08x" % w for w in ir3.program(PROG["fo20"])]
W18IMM, W18WRD = W18[0], W18[1]
W20PAIRS = (W20[0], W20[1], W20[2], W20[3], W20[4], W20[5])

PHYS = "0x97912000"
SWEEP_PHYS = "0x95a64000"
OTHER_PHYS = "0x978f6000"


def dword(prog, b=0x40, g=0x40, r=0x40):
    return ((MARK[prog] << 24) | ((r & 0xFF) << 16) |
            ((g & 0xFF) << 8) | (b & 0xFF))


# ---- the per-row map -------------------------------------------------------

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


# ---- the baseline world (the prediction: per-channel read) ----------------
#
# The references read fo20's distinct channels: fo6 = 0x40bf8000 (B 0x00,
# G 0x80, R 0xbf) plus a 0xff rail on 144 quads, fo7 = 0x60bf8000 plus a
# 0xff rail on 153 quads (the same minority shape as b700's references).
# fo18 = 0x50bf8099 (B the immediate 0x99, G/R the previous draw's reads).
# fo20 = flat 0x58bf8000.

FO6_REF = [
    (0x40bf8000, 3952) + FULL,
    (0x40bf80ff, 144) + FULL + ("lattice",),
]
FO7_REF = [
    (0x60bf8000, 3943) + FULL,
    (0x60bf80ff, 153) + FULL + ("lattice",),
]
FO6_PREVB = [
    (0x40000000, 3952) + FULL,
    (0x400000ff, 144) + FULL + ("lattice",),
]
FO7_PREVB = [
    (0x60000000, 3943) + FULL,
    (0x600000ff, 153) + FULL + ("lattice",),
]
FO18_BOX = [
    (0x50bf8099, 4096) + FULL,
]
FO20_BOX = [
    (0x58bf8000, 4096) + FULL,
]

BASE = {"fo6": FO6_REF, "fo7": FO7_REF, "fo18": FO18_BOX,
        "fo20": FO20_BOX,
        "fo8": [(0x70404040, 4096) + FULL],
        "fo14": [(0xc0404040, 4096) + FULL]}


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

    def __init__(self, build="b701"):
        self.build = build
        self.lines = []
        self.seq = 100
        self.captured = True
        self.ident = IDENT[build]
        self.cycle = CYCLE[build]
        self.bbox = True
        self.witness = "full"
        self.inherit = False
        self.ident_line = True
        self.rowhist = True
        self.wl = []

    def witness_line(self, prog, w, h, swap):
        return (
            "OP2 GPU8916 F4b-2d: b701 DISTINCT band %ux%u prog "
            "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
            "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u "
            "swap %u mrt0 %u"
            % (w, h, prog, H1, CLIP, H3, FSP, VSP, swap, 0))

    def band(self, prog, top, landed=4, hist=True, enc=None, band_line=True,
             cat=None, refused=False, phys=None, hist_phys=None,
             hist_box=64, seq_override=None, rowhist=None, corrupt=None,
             short=None, witness=None, height=None):
        if refused:
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 REFUSED by "
                "drawSurface -- the reason is the line above this one")
            return self
        s0 = self.seq
        s1 = s0 + 2
        self.seq = s1
        phys = phys or PHYS
        w = 1242
        h = height if height is not None else HEIGHT.get(prog, 512)
        swap = SWAP.get(prog, 0)
        self.wl.append((prog, w, h, swap, witness))
        # ---- the program decode
        rb, rg, rr = enc if enc else READS[prog]
        if band_line:
            if prog == "fo18":
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b699 CONSTB %ux%u prog "
                    "ca_uber_fragment_lp0_cp0_fo18 B imm %s word %s "
                    "G r%d.x R r%d.x -- constant-B probe: B is mov.f32f32 "
                    "r0.x, 0.6 (0x99), not a register read"
                    % (w, h, W18IMM, W18WRD, rg, rr))
            elif prog == "fo20":
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b701 DISTINCT %ux%u prog "
                    "ca_uber_fragment_lp0_cp0_fo20 B %s/%s G %s/%s "
                    "R %s/%s -- distinct-channel probe: B <- c0.x "
                    "(0x00), G <- 0.5 (0x80), R <- 0.75 (0xbf), marker 0x58"
                    % ((w, h) + W20PAIRS))
            else:
                c = cat if cat else (CAT[prog],) * 3
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b674 BAND %ux%u prog "
                    "ca_uber_fragment_lp0_cp0_%s cat %d%d%d src 0x%08x "
                    "0x%08x 0x%08x -> B r%d.x G r%d.x R r%d.x -- no texel "
                    "predicted; fields decoded from the words"
                    % (w, h, prog, c[0], c[1], c[2], 0x00000004,
                       0x0000000c, 0x00000004, rb, rg, rr))
        first = top[0][0] if top else 0
        self.lines.append(
            "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys %s "
            "landed %u changed %u/4096 first 0x%08x rows 0..63 cols 0..63 "
            "outside 1 us 41286 lock 1 waited 0 band 1242x%d seq %u..%u "
            "prog ca_uber_fragment_lp0_cp0_%s"
            % (phys, landed, sum(t[1] for t in top) if landed == 4 else 0,
               first, h, s0, s1, prog))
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

    def witness_text(self, prog, w, h, swap, mode):
        if mode == "full":
            return self.witness_line(prog, w, h, swap)
        if mode == "garbled":
            return (
                "OP2 GPU8916 F4b-2d: b701 DISTINCT band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x (fields dropped)"
                % (w, h, prog, H1))
        if mode == "wrongclip":
            return (
                "OP2 GPU8916 F4b-2d: b701 DISTINCT band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x018b1000 hlsq3 0x%08x fsfp %u vsfp %u "
                "swap %u mrt0 0"
                % (w, h, prog, H1, H3, FSP, VSP, swap))
        if mode == "wrongfp":
            return (
                "OP2 GPU8916 F4b-2d: b701 DISTINCT band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp 1 vsfp 1 "
                "swap %u mrt0 0"
                % (w, h, prog, H1, CLIP, H3, swap))
        if mode == "wrongprog":
            return (
                "OP2 GPU8916 F4b-2d: b701 DISTINCT band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_fo8 hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u "
                "swap 0 mrt0 0"
                % (w, h, H1, CLIP, H3, FSP, VSP))
        if mode == "wrongmrt":
            return (
                "OP2 GPU8916 F4b-2d: b701 DISTINCT band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u "
                "swap %u mrt0 1"
                % (w, h, prog, H1, CLIP, H3, FSP, VSP, swap))
        if mode == "wrongswap19":
            return self.witness_line(prog, w, h, 3)
        if mode == "wrongswap6":
            return self.witness_line(prog, w, h, 3)
        if mode == "wrongheight":
            return self.witness_line(prog, w, 256, swap)
        return ""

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
        if self.build == "b701":
            if self.inherit:
                out.append(IDENT["b696"])
            if self.ident_line:
                out.append(self.ident + " -- the band runs fo6/fo7/fo18/fo20: "
                           "fo18 writes B from the immediate 0.6 (0x99); fo20 "
                           "writes B <- c0.x (0x00), G <- 0.5 (0x80), R <- "
                           "0.75 (0xbf) with marker 0x58, in slot 3 (the last "
                           "draw before the next pass's fo6)")
            for (prog, w, h, swap, wm) in self.wl:
                mode = self.witness if wm is None else wm
                line = self.witness_text(prog, w, h, swap, mode)
                if line:
                    out.append(line)
        else:
            out.append(self.ident + " -- the band runs fo6/fo7/fo8/fo14")
        out += self.lines
        if self.captured:
            out.append("=== captured 1048576 bytes ===")
        return "\n".join(out) + "\n"


def world(cycles=1, bbox=True, sweep=False, **over):
    log = Log()
    log.bbox = bbox
    if sweep:
        # the plugin's arm sweep runs the first two slots of the cycle into
        # the client surface with registers 0/0/0.5 (b696 seq 258..262).
        log.control()
        log.band("fo6", [(0x40800000, 3952) + FULL,
                         (0x408000ff, 144) + FULL + ("lattice",)],
                 phys=SWEEP_PHYS)
        log.control()
        log.band("fo7", [(0x60800000, 3943) + FULL,
                         (0x608000ff, 153) + FULL + ("lattice",)],
                 phys=SWEEP_PHYS)
    for _ in range(cycles):
        for p in log.cycle:
            log.control()
            log.band(p, over.get(p, BASE[p]))
    return log


FIXTURES = {}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


ALLOW_DUP = {
    "ref7_changed": "same refusal: the 256 reference moved instead of the 512 one",
    "refdisagree": "same refusal: the two references disagree instead of one leaving the named states",
    "constd_badminor": "same refusal: a non-rail minority instead of a two-channel minority",
    "constd_bneqg": "same refusal: a wrong majority instead of a two-channel minority",
    "constb_badminor": "same refusal: a non-rail minority instead of an unexpected majority",
    "constb_regstate": "same refusal: the register state written instead of the wrong byte order",
    "constdenc": "same refusal: the distinct-channel words moved instead of the register decode",
    "constbenc": "same refusal: the constant-B word moved instead of the register decode",
    "garbled": "same refusal: the witness is present but unparseable instead of absent",
    "missingwitness": "same refusal: one program's witness is absent instead of all",
    "wrongfp": "same refusal: the footprint did not move instead of the stream",
    "wrongprog": "same refusal: the witness names a program outside the cycle",
    "wrongmrt": "same refusal: SP_FS_MRT[0].REGID moved instead of the stream",
    "wrongswap6": "same refusal: a non-fo20 draw reports swap 3 instead of fo20 reporting 0",
    "b696image": "same refusal: an earlier build instead of no identity at all",
    "misattributed": "same fault",
    "wrongtarget": "same fault: the histogram is attributed to the wrong target instead of no draw",
    "nocapture": "same refusal: cut short instead of empty",
    "rowhistshort": "same refusal: the map is truncated instead of summing wrong",
    "sweep": "same finding, the arm sweep's fo6/fo7 draws (0x40800000/0x60800000) also present",
    "inherited": "same finding, log also carries the predecessor's identity",
    "witnessident": "same finding, identity carried by the per-draw witness",
}


# ---- the answers b701 can give --------------------------------------------

SAME = {"fo6": FO6_REF, "fo7": FO7_REF}
PREVB = {"fo6": FO6_PREVB, "fo7": FO7_PREVB}

FO18_RAIL = [
    (0x50bf8099, 3840) + FULL,
    (0x50bf8000, 112) + FULL + ("lattice",),
    (0x50bf80ff, 144) + FULL + ("lattice",),
]
FO20_RAIL = [
    (0x58bf8000, 3943) + FULL,
    (0x58bf80ff, 153) + FULL + ("lattice",),
]


@fixture("predicted", "pass_distinct_flat_ref_same_map_na")
def _():
    # THE PREDICTION (per-channel read): fo20 writes B 0x00, G 0x80, R 0xbf;
    # the references read 0x40bf8000 / 0x60bf8000.
    return world()


@fixture("prevb", "pass_distinct_flat_ref_prevb_map_na")
def _():
    # G/R follow the previous draw's B output: the references read
    # 0x40000000 / 0x60000000.
    return world(**PREVB)


@fixture("constd_rail_same", "pass_distinct_rail_ref_same_map_same")
def _():
    # fo20 rails in the same fragment set as its same-height reference (fo7,
    # 153 quads) and on the same rail value 0xff.
    return world(fo20=FO20_RAIL)


@fixture("constd_rail_diff", "pass_distinct_rail_ref_same_map_differs")
def _():
    return world(fo20=[(0x58bf8000, 3943) + FULL,
                       (0x58bf80ff, 153) + FULL + ("rowband",)])


@fixture("constb_rail_same", "pass_distinct_flat_ref_same_map_same")
def _():
    # fo18 carries a rail whose fragment set equals the same-height
    # reference's (fo6, 144 quads).
    return world(fo18=[(0x50bf8099, 3952) + FULL,
                       (0x50bf80ff, 144) + FULL + ("lattice",)])


@fixture("constb_rail_diff", "pass_distinct_flat_ref_same_map_differs")
def _():
    return world(fo18=[(0x50bf8099, 3952) + FULL,
                       (0x50bf80ff, 144) + FULL + ("rowband",)])


@fixture("sweep", "pass_distinct_flat_ref_same_map_na")
def _():
    # The arm sweep's fo6/fo7 draws are joined and must not break the map
    # equality (they are filtered by majority) or the reference check.
    return world(sweep=True)


@fixture("inherited", "pass_distinct_flat_ref_same_map_na")
def _():
    log = world()
    log.inherit = True
    return log


@fixture("witnessident", "pass_distinct_flat_ref_same_map_na")
def _():
    log = world()
    log.ident_line = False
    return log


# ---- refusals: the probes are not in a state the prediction names --------

@fixture("constd_unexpected", "partial_constd_unexpected")
def _():
    # fo20 minority changes two channels: not a single-channel rail.
    return world(fo20=[(0x58bf8000, 3840) + FULL,
                       (0x58bfffff, 112) + FULL + ("lattice",),
                       (0x58bf80ff, 144) + FULL + ("lattice",)])


@fixture("constd_badminor", "partial_constd_unexpected")
def _():
    # fo20 minority changes one channel to a non-rail value (0x40).
    return world(fo20=[(0x58bf8000, 3952) + FULL,
                       (0x58bf8040, 144) + FULL + ("lattice",)])


@fixture("constd_bneqg", "partial_constd_unexpected")
def _():
    # fo20 majority 0x58bf4000: G = 0x40 instead of 0x80.
    return world(fo20=[(0x58bf4000, 4096) + FULL])


@fixture("constb_unexpected", "partial_constb_unexpected")
def _():
    # fo18 majority carries the wrong B byte (0xbf instead of 0x99).
    return world(fo18=[(0x50bf80bf, 4096) + FULL])


@fixture("constb_badminor", "partial_constb_unexpected")
def _():
    # A minority that is not a single-channel rail (G changed to a
    # non-rail value 0x40).
    return world(fo18=[(0x50bf8099, 3840) + FULL,
                       (0x50bf4099, 112) + FULL + ("lattice",),
                       (0x50bf80ff, 144) + FULL + ("lattice",)])


@fixture("constb_regstate", "partial_constb_unexpected")
def _():
    # The immediate was NOT written: B carries 0xbf instead of 0x99.
    return world(fo18=[(0x50bf80bf, 4096) + FULL])


# ---- refusals: the references moved --------------------------------------

@fixture("ref_changed", "partial_reference_changed")
def _():
    # A reference state the prediction does not name (0xc0 in the B byte).
    return world(fo6=[(0x40bf80c0, 3840) + FULL,
                      (0x40bf8000, 112) + FULL + ("lattice",),
                      (0x40bf80ff, 144) + FULL + ("lattice",)])


@fixture("ref7_changed", "partial_reference_changed")
def _():
    return world(fo7=[(0x60bf80c0, 3824) + FULL,
                      (0x60bf8000, 119) + FULL + ("lattice",),
                      (0x60bf80ff, 153) + FULL + ("lattice",)])


@fixture("refdisagree", "partial_reference_changed")
def _():
    # fo6 reads the per-channel state while fo7 reads the prev-B state.
    return world(fo7=FO7_PREVB)


# ---- the witness: the precondition of the whole boot ---------------------

@fixture("nowitness", "invalid_no_isolate_witness")
def _():
    log = world()
    log.witness = "none"
    return log


@fixture("garbled", "invalid_no_isolate_witness")
def _():
    log = world()
    log.witness = "garbled"
    return log


@fixture("missingwitness", "invalid_no_isolate_witness")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], witness=("none" if p == "fo20" else None))
    return log


@fixture("witnesswrong", "invalid_isolate_not_carried")
def _():
    log = world()
    log.witness = "wrongclip"
    return log


@fixture("wrongfp", "invalid_isolate_not_carried")
def _():
    log = world()
    log.witness = "wrongfp"
    return log


@fixture("wrongprog", "invalid_isolate_not_carried")
def _():
    log = world()
    log.witness = "wrongprog"
    return log


@fixture("wrongmrt", "invalid_isolate_not_carried")
def _():
    log = world()
    log.witness = "wrongmrt"
    return log


@fixture("wrongswap19", "invalid_swap_not_carried")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], witness=("wrongswap19" if p == "fo20" else None))
    return log


@fixture("wrongswap6", "invalid_swap_not_carried")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], witness=("wrongswap6" if p == "fo6" else None))
    return log


@fixture("wrongheight", "invalid_not_same_height")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], witness=("wrongheight" if p == "fo18" else None))
    return log


@fixture("noident", "invalid_wrong_image")
def _():
    # Nothing in the capture names the build: no identity line, no witness
    # and no decode lines.
    log = Log()
    log.ident_line = False
    log.witness = "none"
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], band_line=False)
    return log


@fixture("b696image", "invalid_wrong_image")
def _():
    log = Log(build="b696")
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
        log.band(p, BASE[p], hist_phys=OTHER_PHYS if p == "fo20" else None)
    return log


@fixture("misattributed", "invalid_misattributed")
def _():
    log = world()
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed -- "
        "0x50bf8099 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "seq 999 box 64 tgt 0x97912000 mark 1")
    log.lines.append(
        "OP2 GPU8916 F4b: surface bbox seq 999 -- 0x50bf8099/4096/r0-63/c0-63 "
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
        log.band(p, BASE[p], hist=(p != "fo20"))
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
        log.band(p, BASE[p], enc=(9, 2, 3) if p == "fo6" else None)
    return log


@fixture("constdenc", "invalid_register_encoding")
def _():
    log = world()
    for i, ln in enumerate(log.lines):
        if ("b701 DISTINCT " in ln and
                "prog ca_uber_fragment_lp0_cp0_fo20 " in ln):
            log.lines[i] = ln.replace(W20[1], "0x20244004")
            break
    return log


@fixture("constbenc", "invalid_register_encoding")
def _():
    log = world()
    for i, ln in enumerate(log.lines):
        if "b699 CONSTB " in ln:
            log.lines[i] = ln.replace(W18IMM, "0x3f800000")
            break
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
            log.band(p, [(0x40bf8040, 4000) + FULL,
                         (0xFFbf8040, 96) + FULL + ("lattice",)])
        else:
            log.band(p, BASE[p])
    return log


@fixture("dupmarker", "invalid_duplicate_marker")
def _():
    # fo20's box carries fo18's marker 0x50.
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo20":
            log.band(p, [(0x50bf8099, 4096) + FULL])
        else:
            log.band(p, BASE[p])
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


@fixture("rowhistmismatch", "invalid_rowhist_mismatch")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo20":
            log.band(p, FO20_RAIL, corrupt=0x58bf80ff)
        else:
            log.band(p, BASE[p])
    return log


@fixture("rowhistshort", "invalid_rowhist_mismatch")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo20":
            log.band(p, FO20_RAIL, short=0x58bf80ff)
        else:
            log.band(p, BASE[p])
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
    path = os.path.join(OUT, "b701fx-%s-cycle.log" % name)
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
        [os.path.join(ROOT, "tools", "b701-verdict.sh"), "b701fx-%s" % name],
        capture_output=True, text=True)
    lines = [l for l in res.stdout.splitlines() if l.startswith("VERDICT:")]
    tokens = [l.split()[1] for l in lines]
    return tokens, expect, res.stdout.strip()


def main(argv):
    keep = "--keep" in argv
    print("%-26s %-6s %-58s %s" % ("FIXTURE", "LINES", "VERDICT", "EXPECTED"))
    print("-" * 132)
    fail = 0
    seen = {}
    for name in FIXTURES:
        tokens, expect, raw = run(name)
        if len(tokens) != 1:
            print("%-26s %-6d %-58s %s" % (name, len(tokens),
                                           ",".join(tokens) or "NONE", expect))
            print("   !! NOT EXCLUSIVE -- %d verdict lines" % len(tokens))
            fail += 1
            continue
        tok = tokens[0]
        ok = (tok == expect)
        print("%-26s %-6s %-58s %s%s" % (name, 1, tok, expect,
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
            path = os.path.join(OUT, "b701fx-%s-cycle.log" % name)
            if os.path.exists(path):
                os.remove(path)
    print("-" * 132)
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
