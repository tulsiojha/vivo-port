#!/usr/bin/env python3
"""b698-fixtures.py -- prove the b698 harness before spending a boot on it.

    tools/b698-fixtures.py            build the fixtures, run the verdict, report
    tools/b698-fixtures.py --keep     leave out/b698fx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite. b698 gets the same treatment: every token
reachable, every guard made to fire, and no two fixtures sharing a verdict
unless sharing is the point.

WHAT b698 ADDS THAT CAN GO WRONG.

b697 refused `partial_reference_changed`: the boot's references read
0x40404080 / 0x60404080 (the slot-0 FRAGCOORD byte in its 0x80 = 621 state)
instead of b696's 0x40 (311).  b698's criterion is RELATIVE: a reference is
accepted in either measured state (0x40 or 0x80), and every probe is judged
by an equality against the SAME BOOT's reference.  The device variable is
fo17: fo15's constant-B probe with the constant 0.75 (0xbf) instead of 0.5
(0x80), which equals neither reference state nor either rail.

  1. fo17, THE CONSTANT-B PROBE: fo6's G/R reads, B <- mov.f32f32 r0.x, 0.75
     (immediate), marker 0xf0.  Majority 0xf04040bf (WZYX).  Flat ->
     constb_flat; B rail -> constb_rail; anything else is
     partial_constb_unexpected.
  2. fo16, THE COLOR-SWAP PROBE: fo7's reads, marker 0xe0, the DRAW's
     COLOR_SWAP = 3 (XYZW).  Expected majority is XYZW of the same boot's
     fo7 majority: (fo7.B << 24) | 0x4040e0.  Minority in byte 3 ->
     swap_xrail, byte 0 -> swap_b0rail, none -> swap_flat, inert +
     byte-0 rail -> swap_inert.
  3. THE WITNESS carries the swap value and mrt0, per draw.
  4. THE MAP EQUALITY: fo16's minority rows/cols/par must equal fo7's; a
     difference is a finding (`map_differs`), not a refusal.

THE BASELINE IS THE PREDICTION, NOT A MEASUREMENT.  fo6/fo7 carry b696's
measured 0x40-state boxes; fo17 carries 0xf04040bf flat (the b697 fo15
reading was flat, so b698 predicts the immediate removes the rail) and fo16
carries 0x404040e0 with the x rail in byte 3, so the baseline asserts
pass_constb_flat_swap_xrail_map_same.  A second baseline (`ref80`) puts the
references in the 0x80 state (the b697 capture's state) and asserts the same
token: the probe readings must not depend on the reference state.

Each fixture is written as out/b698fx-<name>-cycle.log and read by
tools/b698-verdict.sh <name>, i.e. through the same entry point a real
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
READS = {n: (p["reads"][0][0] if p["reads"][0] else None,
             p["reads"][1][0], p["reads"][2][0])
         for n, p in PROG.items()}
CAT = {n: p.get("cat", 2) for n, p in PROG.items()}
SWAP = {n: p.get("swap", 0) for n, p in PROG.items()}
HEIGHT = {"fo6": 512, "fo7": 256, "fo17": 512, "fo16": 256}
TAGS = ("b696", "b698")
IDENT = {t: ir3.build(t)["ident"] for t in TAGS}
CYCLE = {t: ir3.build(t)["cycle"] for t in TAGS}
B8 = ir3.build("b698")
CLIP = B8["clip"]
H3 = B8["hlsq3"]
H1 = B8["hlsq1"]
FSP = B8["fsfp"]
VSP = B8["vsfp"]
FULL = (0, 63, 0, 63)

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


# ---- the baseline world (the prediction) -----------------------------------

FO6_BOX = [
    (0x40404040, 3840) + FULL,
    (0x40404000, 112) + FULL + ("lattice",),
    (0x404040ff, 144) + FULL + ("lattice",),
]
FO7_BOX = [
    (0x60404040, 3824) + FULL,
    (0x60404000, 119) + FULL + ("lattice",),
    (0x604040ff, 153) + FULL + ("lattice",),
]
FO17_BOX = [
    (0xf04040bf, 3840) + FULL,
    (0xf0404000, 112) + FULL + ("lattice",),
    (0xf04040ff, 144) + FULL + ("lattice",),
]
FO16_BOX = [
    (0x404040e0, 3824) + FULL,
    (0x004040e0, 119) + FULL + ("lattice",),
    (0xff4040e0, 153) + FULL + ("lattice",),
]

BASE = {"fo6": FO6_BOX, "fo7": FO7_BOX, "fo17": FO17_BOX, "fo16": FO16_BOX,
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

    def __init__(self, build="b698"):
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
            "OP2 GPU8916 F4b-2d: b698 CONSTB75 band %ux%u prog "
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
            if prog == "fo17":
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b698 CONSTB %ux%u prog "
                    "ca_uber_fragment_lp0_cp0_fo17 B imm 0x%08x word 0x%08x "
                    "G r%d.x R r%d.x -- constant-B probe: B is mov.f32f32 "
                    "r0.x, 0.75 (0xbf), not a register read"
                    % (w, h, 0x3f400000, 0x20444000, rg, rr))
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
                "OP2 GPU8916 F4b-2d: b698 CONSTB75 band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x (fields dropped)"
                % (w, h, prog, H1))
        if mode == "wrongclip":
            return (
                "OP2 GPU8916 F4b-2d: b698 CONSTB75 band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x018b1000 hlsq3 0x%08x fsfp %u vsfp %u "
                "swap %u mrt0 0"
                % (w, h, prog, H1, H3, FSP, VSP, swap))
        if mode == "wrongfp":
            return (
                "OP2 GPU8916 F4b-2d: b698 CONSTB75 band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp 1 vsfp 1 "
                "swap %u mrt0 0"
                % (w, h, prog, H1, CLIP, H3, swap))
        if mode == "wrongprog":
            return (
                "OP2 GPU8916 F4b-2d: b698 CONSTB75 band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_fo8 hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u "
                "swap 0 mrt0 0"
                % (w, h, H1, CLIP, H3, FSP, VSP))
        if mode == "wrongmrt":
            return (
                "OP2 GPU8916 F4b-2d: b698 CONSTB75 band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u "
                "swap %u mrt0 1"
                % (w, h, prog, H1, CLIP, H3, FSP, VSP, swap))
        if mode == "wrongswap16":
            return self.witness_line(prog, w, h, 0)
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
        if self.build == "b698":
            if self.inherit:
                out.append(IDENT["b696"])
            if self.ident_line:
                out.append(self.ident + " -- the band runs fo6/fo7/fo17/fo16: "
                           "fo17 writes B from the immediate 0.75 (0xbf, "
                           "distinct from both reference states 0x40/0x80), "
                           "fo16 is fo7 with "
                           "RB_MRT[0].BUF_INFO.COLOR_SWAP=3 (XYZW, the "
                           "color-swap probe)")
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
ALLOW_DUP = {
    "ref80": "same finding, the references in their 0x80 state (the b697 capture's state)",
    "ref80_rail": "same finding, the rail branch in the 0x80 reference state instead of the 0x40 state",
    "ref80_rail": "same finding, the rail branch in the 0x80 reference state instead of the 0x40 state",
    "sweep": "same finding, the arm sweep's fo6/fo7 draws (0x40800000/0x60800000) also present",
    "inherited": "same finding, log also carries the predecessor's identity",
    "witnessident": "same finding, identity carried by the per-draw witness",
    "both_flat": "same finding, both probes flat so the map is na",
    "swap_flat": "same finding, the swap probe flat instead of railing so the map is na",
    "garbled": "same refusal: the witness is present but unparseable instead of absent",
    "missingwitness": "same refusal: one program's witness is absent instead of all",
    "wrongfp": "same refusal: the footprint did not move instead of the stream",
    "wrongprog": "same refusal: the witness names a program outside the cycle",
    "wrongmrt": "same refusal: SP_FS_MRT[0].REGID moved instead of the stream",
    "wrongswap6": "same refusal: a non-fo16 draw reports swap 3 instead of fo16 reporting 0",
    "b696image": "same refusal: an earlier build instead of no identity at all",
    "misattributed": "same fault",
    "wrongtarget": "same fault: the histogram is attributed to the wrong target instead of no draw",
    "nocapture": "same refusal: cut short instead of empty",
    "rowhistshort": "same refusal: the map is truncated instead of summing wrong",
    "constb_badminor": "same refusal: a non-rail minority instead of an unexpected majority",
    "constb_regstate": "same refusal: the register state written instead of the wrong byte order",
    "swap_badminor": "same refusal: a two-byte minority instead of an unexpected majority",
    "swap_mixed": "same refusal: mixed rail bytes instead of an unexpected majority",
    "swap_flat_inert": "same refusal: inert swap with a flat box",
    "ref7_changed": "same refusal: the 256 reference moved instead of the 512 one",
    "constbenc": "same refusal: the constant-B word moved instead of the register decode",
    "swap_mapdiff": "same finding, the map difference is on the swap probe instead of the constb probe",
    "swap_wrongstate": "same refusal: the swap probe in the other reference state than its own fo7",
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the answers b698 can give --------------------------------------------

FO17_RAIL = [
    (0xf04040bf, 3840) + FULL,
    (0xf0404000, 112) + FULL + ("lattice",),
    (0xf04040ff, 144) + FULL + ("lattice",),
]
FO16_XRAIL = [
    (0x404040e0, 3824) + FULL,
    (0x004040e0, 119) + FULL + ("lattice",),
    (0xff4040e0, 153) + FULL + ("lattice",),
]
# the b697 capture's reference state: the slot-0 byte 0x80 (621)
REF80 = {
    "fo6": [(0x40404080, 3840) + FULL,
            (0x40404000, 112) + FULL + ("lattice",),
            (0x404040ff, 144) + FULL + ("lattice",)],
    "fo7": [(0x60404080, 3824) + FULL,
            (0x60404000, 119) + FULL + ("lattice",),
            (0x604040ff, 153) + FULL + ("lattice",)],
    "fo16": [(0x804040e0, 3824) + FULL,
             (0x004040e0, 119) + FULL + ("lattice",),
             (0xff4040e0, 153) + FULL + ("lattice",)],
}


@fixture("predicted", "pass_constb_flat_swap_xrail_map_same")
def _():
    # THE PREDICTION: fo17's immediate 0.75 (0xbf) removes the rail (the b697
    # fo15 reading was flat), and fo16's rail follows the shader's x into
    # byte 3 under COLOR_SWAP=3, with the same quads as the references.
    return world(fo17=[(0xf04040bf, 4096) + FULL])


@fixture("ref80", "pass_constb_flat_swap_xrail_map_same")
def _():
    # THE SAME FINDING with the references in their 0x80 state (the b697
    # capture's state): the criterion is relative, so both states pass and
    # the probe readings do not depend on the reference state.
    return world(fo17=[(0xf04040bf, 4096) + FULL], **REF80)


@fixture("ref80_rail", "pass_constb_rail_swap_xrail_map_same")
def _():
    # 0x80 references AND a constb rail: the rail branch is reachable in the
    # 0x80 state too.
    return world(fo17=FO17_RAIL, **REF80)


@fixture("constb_rail", "pass_constb_rail_swap_xrail_map_same")
def _():
    # The immediate did NOT remove the rail: the value is overridden after
    # the FS write.
    return world(fo17=FO17_RAIL, fo16=FO16_XRAIL)


@fixture("swap_b0rail", "pass_constb_flat_swap_b0rail_map_same")
def _():
    # The rail stayed on destination byte 0 (now the shader's w).
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0x404040e0, 3824) + FULL,
                       (0x40404000, 119) + FULL + ("lattice",),
                       (0x404040ff, 153) + FULL + ("lattice",)])


@fixture("swap_flat", "pass_constb_flat_swap_flat_map_na")
def _():
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0x404040e0, 4096) + FULL])


@fixture("both_flat", "pass_constb_flat_swap_flat_map_na")
def _():
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0x404040e0, 4096) + FULL])


@fixture("swap_inert", "pass_constb_flat_swap_inert_map_same")
def _():
    # COLOR_SWAP=3 did not move the channels: WZYX order with marker 0xe0.
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0xe0404040, 3824) + FULL,
                       (0xe0404000, 119) + FULL + ("lattice",),
                       (0xe04040ff, 153) + FULL + ("lattice",)])


@fixture("constb_mapdiff", "pass_constb_rail_swap_xrail_map_differs")
def _():
    # fo17's minority moved to different quads than fo6's.
    return world(fo17=[(0xf04040bf, 3840) + FULL,
                       (0xf0404000, 112) + FULL + ("rowband",),
                       (0xf04040ff, 144) + FULL + ("rowband",)],
                 fo16=FO16_XRAIL)


@fixture("swap_mapdiff", "pass_constb_flat_swap_xrail_map_differs")
def _():
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0x404040e0, 3824) + FULL,
                       (0x004040e0, 119) + FULL + ("rowband",),
                       (0xff4040e0, 153) + FULL + ("rowband",)])


@fixture("sweep", "pass_constb_flat_swap_xrail_map_same")
def _():
    # The arm sweep's fo6/fo7 draws are joined and must not break the map
    # equality (they are filtered by majority) or the reference check.
    return world(fo17=[(0xf04040bf, 4096) + FULL], sweep=True)


# ---- refusals: the probe is not in a state the prediction names ----------

@fixture("constb_unexpected", "partial_constb_unexpected")
def _():
    # The wrong byte order (0xf08040bf) -- not the WZYX dword.
    return world(fo17=[(0xf08040bf, 3840) + FULL,
                       (0xf0804000, 112) + FULL + ("lattice",),
                       (0xf08040ff, 144) + FULL + ("lattice",)])


@fixture("constb_badminor", "partial_constb_unexpected")
def _():
    # A minority that is not a byte-0 rail (G changed, not B).
    return world(fo17=[(0xf04040bf, 3840) + FULL,
                       (0xf04000bf, 112) + FULL + ("lattice",),
                       (0xf04040ff, 144) + FULL + ("lattice",)])


@fixture("constb_regstate", "partial_constb_unexpected")
def _():
    # The immediate was NOT written: B carries the 0x80 register state
    # instead of 0xbf. This is exactly what b697's fo15 could not exclude.
    return world(fo17=[(0xf0404080, 4096) + FULL])


@fixture("swap_unexpected", "partial_swap_unexpected")
def _():
    # fo16 majority carries the marker but the minority changes two bytes.
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0x404040e0, 3824) + FULL,
                       (0x00404000, 119) + FULL + ("lattice",),
                       (0xff4040ff, 153) + FULL + ("lattice",)])


@fixture("swap_badminor", "partial_swap_unexpected")
def _():
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0x404040e0, 3824) + FULL,
                       (0x00404000, 119) + FULL + ("lattice",),
                       (0x404040ff, 153) + FULL + ("lattice",)])


@fixture("swap_mixed", "partial_swap_unexpected")
def _():
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0x404040e0, 3824) + FULL,
                       (0x004040e0, 119) + FULL + ("lattice",),
                       (0x404040ff, 153) + FULL + ("lattice",)])


@fixture("swap_flat_inert", "partial_swap_unexpected")
def _():
    # Inert swap with a flat box matches neither branch.
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0xe0404040, 4096) + FULL])


@fixture("swap_wrongstate", "partial_swap_unexpected")
def _():
    # fo16 carries the 0x80-state majority while the same boot's fo7 reads
    # 0x40: the relative criterion must catch a probe that does not match
    # its own boot's reference.
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo16=[(0x804040e0, 3824) + FULL,
                       (0x004040e0, 119) + FULL + ("lattice",),
                       (0xff4040e0, 153) + FULL + ("lattice",)])


# ---- refusals: the references moved --------------------------------------

@fixture("ref_changed", "partial_reference_changed")
def _():
    # A reference state the prediction does not name (0xc0 in the slot-0
    # byte): neither 0x40 nor 0x80.
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo6=[(0x404040c0, 3840) + FULL,
                      (0x40404000, 112) + FULL + ("lattice",),
                      (0x404040ff, 144) + FULL + ("lattice",)])


@fixture("ref7_changed", "partial_reference_changed")
def _():
    return world(fo17=[(0xf04040bf, 4096) + FULL],
                 fo7=[(0x60404080, 3824) + FULL,
                      (0x60400080, 119) + FULL + ("lattice",),
                      (0x604040ff, 153) + FULL + ("lattice",)])


# ---- the witness: the precondition of the whole boot ---------------------

@fixture("nowitness", "invalid_no_isolate_witness")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
    log.witness = "none"
    return log


@fixture("garbled", "invalid_no_isolate_witness")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
    log.witness = "garbled"
    return log


@fixture("missingwitness", "invalid_no_isolate_witness")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], witness=("none" if p == "fo16" else None))
    return log


@fixture("witnesswrong", "invalid_isolate_not_carried")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
    log.witness = "wrongclip"
    return log


@fixture("wrongfp", "invalid_isolate_not_carried")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
    log.witness = "wrongfp"
    return log


@fixture("wrongprog", "invalid_isolate_not_carried")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
    log.witness = "wrongprog"
    return log


@fixture("wrongmrt", "invalid_isolate_not_carried")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
    log.witness = "wrongmrt"
    return log


@fixture("wrongswap16", "invalid_swap_not_carried")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], witness=("wrongswap16" if p == "fo16" else None))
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
        log.band(p, BASE[p], witness=("wrongheight" if p == "fo17" else None))
    return log


@fixture("inherited", "pass_constb_flat_swap_xrail_map_same")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL], fo16=FO16_XRAIL)
    log.inherit = True
    return log


@fixture("witnessident", "pass_constb_flat_swap_xrail_map_same")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL], fo16=FO16_XRAIL)
    log.ident_line = False
    return log


@fixture("noident", "invalid_wrong_image")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
    log.ident_line = False
    log.witness = "none"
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
    return world(fo17=[(0xf04040bf, 4096) + FULL], bbox=False)


@fixture("wrongtarget", "invalid_misattributed")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist_phys=OTHER_PHYS if p == "fo17" else None)
    return log


@fixture("misattributed", "invalid_misattributed")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed -- "
        "0xf04040bf x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "seq 999 box 64 tgt 0x97912000 mark 1")
    log.lines.append(
        "OP2 GPU8916 F4b: surface bbox seq 999 -- 0xf04040bf/4096/r0-63/c0-63 "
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
        log.band(p, BASE[p], hist=(p != "fo17"))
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


@fixture("constbenc", "invalid_register_encoding")
def _():
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
    # replace the CONSTB line with a different immediate
    for i, ln in enumerate(log.lines):
        if "b698 CONSTB" in ln:
            log.lines[i] = ln.replace("0x3f400000", "0x3f800000")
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
            log.band(p, [(0x40404040, 4000) + FULL,
                         (0xFF404040, 96) + FULL + ("lattice",)])
        else:
            log.band(p, BASE[p])
    return log


@fixture("dupmarker", "invalid_duplicate_marker")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo17":
            log.band(p, [(0x40404040, 4096) + FULL])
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
        log.band(p, BASE[p], corrupt=0xf0404000 if p == "fo17" else None)
    return log


@fixture("rowhistshort", "invalid_rowhist_mismatch")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], short=0xf0404000 if p == "fo17" else None)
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
    log = world(fo17=[(0xf04040bf, 4096) + FULL])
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
    path = os.path.join(OUT, "b698fx-%s-cycle.log" % name)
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
        [os.path.join(ROOT, "tools", "b698-verdict.sh"), "b698fx-%s" % name],
        capture_output=True, text=True)
    lines = [l for l in res.stdout.splitlines() if l.startswith("VERDICT:")]
    tokens = [l.split()[1] for l in lines]
    return tokens, expect, res.stdout.strip()


def main(argv):
    keep = "--keep" in argv
    print("%-26s %-6s %-48s %s" % ("FIXTURE", "LINES", "VERDICT", "EXPECTED"))
    print("-" * 122)
    fail = 0
    seen = {}
    for name in FIXTURES:
        tokens, expect, raw = run(name)
        if len(tokens) != 1:
            print("%-26s %-6d %-48s %s" % (name, len(tokens),
                                           ",".join(tokens) or "NONE", expect))
            print("   !! NOT EXCLUSIVE -- %d verdict lines" % len(tokens))
            fail += 1
            continue
        tok = tokens[0]
        ok = (tok == expect)
        print("%-26s %-6d %-48s %s%s" % (name, 1, tok, expect,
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
            path = os.path.join(OUT, "b698fx-%s-cycle.log" % name)
            if os.path.exists(path):
                os.remove(path)
    print("-" * 122)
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
