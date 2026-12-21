#!/usr/bin/env python3
"""b703b-fixtures.py -- prove the b703b harness before spending a boot on it.

    tools/b703b-fixtures.py            build the fixtures, run the verdict, report
    tools/b703b-fixtures.py --keep     leave out/b703bfx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite. b703b gets the same treatment: every verdict
category reachable, every guard made to fire, and no two fixtures sharing a
verdict unless sharing is the point.

WHAT b703b IS.  b703a (docs/11 7.279) showed a fragment program switch does
not clear the persistent slot read (SRC1 of the FS mul returns the previous
draw's RGB).  The next candidate mechanism is RE-DECLARATION: the band's
stream already declares its FS program once per draw (SP_FS_OBJ_START write
+ CP_LOAD_STATE FS SHADER + FS CONSTANTS, 34 dwords).  b703b emits that same
declaration a SECOND time, immediately after the first, and changes nothing
else: same cycle fo21/fo7/fo18/fo20, same fo20 -> surface 1 redirect, same
constants and geometry.

The two pre-registered answers (docs/11 7.280):

  STATE_PERSISTED       fo21 0x69bf8000 (reads fo20's B 0x00, G 0x80,
                        R 0xbf), fo7 0x60bf8000, fo18 0x50bf8099,
                        fo20 0x58bf8000 on surface 1
  PROGRAM_REDECL_RESET  fo21 0x69000000 (reads cleared to 0x00),
                        fo7 0x60000000, fo18 0x50000099,
                        fo20 0x58bf8000 on surface 1

Each majority may carry the b696 single-channel rail minority (one channel
byte at 0x00/0xff, A unchanged).  Anything else is INCONCLUSIVE, never forced
into one of the hypotheses.

Each fixture is written as out/b703bfx-<name>-cycle.log and read by
tools/b703b-verdict.sh <name>, i.e. through the same entry point a real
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
HEIGHT = {"fo21": 512, "fo7": 256, "fo18": 512, "fo20": 256}
TAGS = ("b702", "b703", "b703b")
IDENT = {t: ir3.build(t)["ident"] for t in TAGS}
CYCLE = {t: ir3.build(t)["cycle"] for t in TAGS}
B7 = ir3.build("b703b")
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


# ---- the two predicted worlds ---------------------------------------------
#
# STATE_PERSISTED: fo21 reads fo20's distinct channels (B 0x00, G 0x80,
# R 0xbf) and carries the 0xff rail on the B byte on 144 quads (the b696
# shape at height 512); fo7 reads fo21's output (same channels) with 153
# quads at height 256; fo18 is 0x50bf8099 flat; fo20 0x58bf8000 flat.
#
# PROGRAM_REDECL_RESET: the extra declaration cleared the reads, so fo21 is 0x69000000
# with the same 0xff rail on 144 quads, fo7 0x60000000 with 153 quads,
# fo18 0x50000099 flat (b700's zero-state form), fo20 0x58bf8000 flat.

FO21_REF = [
    (0x69bf8000, 3952) + FULL,
    (0x69bf80ff, 144) + FULL + ("lattice",),
]
FO7_REF = [
    (0x60bf8000, 3943) + FULL,
    (0x60bf80ff, 153) + FULL + ("lattice",),
]
FO18_BOX = [
    (0x50bf8099, 4096) + FULL,
]
FO20_BOX = [
    (0x58bf8000, 4096) + FULL,
]

FO21_RST = [
    (0x69000000, 3952) + FULL,
    (0x690000ff, 144) + FULL + ("lattice",),
]
FO7_RST = [
    (0x60000000, 3943) + FULL,
    (0x600000ff, 153) + FULL + ("lattice",),
]
FO18_RST = [
    (0x50000099, 4096) + FULL,
]

BASE = {"fo21": FO21_REF, "fo7": FO7_REF, "fo18": FO18_BOX,
        "fo20": FO20_BOX,
        "fo6": [(0x40bf8000, 3952) + FULL,
                (0x40bf80ff, 144) + FULL + ("lattice",)],
        "fo8": [(0x70404040, 4096) + FULL],
        "fo14": [(0xc0404040, 4096) + FULL]}
RESET = {"fo21": FO21_RST, "fo7": FO7_RST, "fo18": FO18_RST,
         "fo20": FO20_BOX}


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

    def __init__(self, build="b703b"):
        self.build = build
        self.prefix = IDENT[build]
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
        self.redirect = True
        self.wl = []
        self.extra = []
        self.decl2 = "ok"
        self.decl2_addr = "0x97913000"

    def witness_line(self, prog, w, h, swap):
        return (
            "OP2 GPU8916 F4b-2d: %s band %ux%u prog "
            "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
            "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u "
            "swap %u mrt0 %u"
            % (self.prefix, w, h, prog, H1, CLIP, H3, FSP, VSP, swap, 0))

    def band(self, prog, top, landed=4, hist=True, enc=None, band_line=True,
             cat=None, refused=False, phys=None, hist_phys=None,
             hist_box=64, seq_override=None, rowhist=None, corrupt=None,
             short=None, witness=None, height=None, changed=None):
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
                    "OP2 GPU8916 F4b-2b: %s %ux%u prog "
                    "ca_uber_fragment_lp0_cp0_fo20 B %s/%s G %s/%s "
                    "R %s/%s -- distinct-channel probe: B <- c0.x "
                    "(0x00), G <- 0.5 (0x80), R <- 0.75 (0xbf), marker 0x58"
                    % ((self.prefix, w, h) + W20PAIRS))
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
        surfno = 1 if (prog == "fo20" and self.redirect) else 2
        if changed is None:
            changed = sum(t[1] for t in top) if landed == 4 else 0
        self.lines.append(
            "OP2 GPU8916 F4b-2b: b587 M3 surface " + str(surfno) + " box 64 phys %s "
            "landed %u changed %u/4096 first 0x%08x rows 0..63 cols 0..63 "
            "outside 1 us 41286 lock 1 waited 0 band 1242x%d seq %u..%u "
            "prog ca_uber_fragment_lp0_cp0_%s"
            % (phys, landed, changed, first, h, s0, s1, prog))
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
                "OP2 GPU8916 F4b-2d: %s band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x (fields dropped)"
                % (self.prefix, w, h, prog, H1))
        if mode == "wrongclip":
            return (
                "OP2 GPU8916 F4b-2d: %s band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x018b1000 hlsq3 0x%08x fsfp %u vsfp %u "
                "swap %u mrt0 0"
                % (self.prefix, w, h, prog, H1, H3, FSP, VSP, swap))
        if mode == "wrongfp":
            return (
                "OP2 GPU8916 F4b-2d: %s band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp 1 vsfp 1 "
                "swap %u mrt0 0"
                % (self.prefix, w, h, prog, H1, CLIP, H3, swap))
        if mode == "wrongprog":
            return (
                "OP2 GPU8916 F4b-2d: %s band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_fo6 hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u "
                "swap 0 mrt0 0"
                % (self.prefix, w, h, H1, CLIP, H3, FSP, VSP))
        if mode == "wrongmrt":
            return (
                "OP2 GPU8916 F4b-2d: %s band %ux%u prog "
                "ca_uber_fragment_lp0_cp0_%s hlsq1 0x%08x XY 4->r1.x "
                "ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u "
                "swap %u mrt0 1"
                % (self.prefix, w, h, prog, H1, CLIP, H3, FSP, VSP, swap))
        if mode == "wrongswap":
            return self.witness_line(prog, w, h, 3)
        if mode == "wrongheight":
            return self.witness_line(prog, w, 256, swap)
        if mode == "conflict":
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

    def decl2_lines(self, prog):
        """The driver's per-submission DECL2 witness, twice per band draw
        (control and surface submissions both build a band stream)."""
        if self.decl2 == "none":
            return []
        if self.decl2 == "partial" and prog == "fo20":
            return []
        name = "ca_uber_fragment_lp0_cp0_" + prog
        d1 = "34"
        d2 = "33" if self.decl2 == "size" else "34"
        addr = self.decl2_addr
        if self.decl2 == "addr" and prog == "fo18":
            addr = "0x97914000"
        ln = ("OP2 GPU8916 F4b-2b: b703b DECL2 prog %s dw %s %s addr %s "
              "-- second FS declaration in the band stream"
              % (name, d1, d2, addr))
        return [ln, ln]

    def text(self):
        out = []
        if self.build in ("b703", "b703b"):
            if self.inherit:
                out.append(IDENT["b702"])
            if self.ident_line:
                out.append(self.ident + " -- the band runs fo21/fo7/fo18/fo20 "
                           "with fo20 redirected to surface 1 and the in-stream "
                           "FS declaration emitted TWICE per band draw")
            for (prog, w, h, swap, wm) in self.wl:
                mode = self.witness if wm is None else wm
                line = self.witness_text(prog, w, h, swap, mode)
                if line:
                    out.append(line)
                if self.build == "b703b":
                    out += self.decl2_lines(prog)
        else:
            out.append(self.ident + " -- the band runs fo6/fo7/fo18/fo20 with "
                       "fo20 redirected to surface 1 (scanout)")
        out += self.lines
        out += self.extra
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


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# The verdict line is "VERDICT: <CATEGORY> [<detail>] -- <message>"; a fixture
# names both, so a shared category with a different reason is still distinct.
ALLOW_DUP = {
    "missingwitness": "same category/detail: one program's witness absent instead of all",
    "garbled": "same category/detail: the witness is unparseable instead of absent",
    "wrongclip": "same category/detail: the clip moved instead of the footprint",
    "wrongfp": "same category/detail: the footprint moved instead of the stream",
    "wrongmrt": "same category/detail: SP_FS_MRT[0].REGID moved instead of the stream",
    "wrongprog": "same category/detail: the witness names a program outside the cycle",
    "constdenc": "same category/detail: the distinct-channel words moved",
    "constbenc": "same category/detail: the constant-B word moved",
    "refused": "same category/detail: one band draw refused instead of the GPU not retiring",
    "nocapture": "same category/detail: the capture was cut short instead of empty",
    "misattributed": "same category/detail: the same fault",
    "wrongtarget": "same category/detail: histogram attributed to the wrong target",
    "rowhistshort": "same category/detail: map truncated instead of summing wrong",
    "fo18wrong": "same category/detail: fo18's B byte wrong instead of fo21's G byte",
    "fo20wrong": "same category/detail: fo20's G byte wrong instead of fo21's G byte",
    "mixed": "same category/detail: fo7 reset instead of fo21 reading an unnamed value",
    "inherited": "same finding, log also carries the predecessor's identity",
    "b702image": "same category/detail: an earlier build's capture instead of no identity at all",
    "witnessident": "same finding, identity carried by the per-draw witness",
    "twoboot": "same verdict: the complete run with an incomplete second boot excluded",
    "twoboot_reset": "same verdict: the reset run with an incomplete second boot excluded",
    "decl2none": "same category/detail: no DECL2 witness at all instead of one program's missing",
    "decl2partial": "same category/detail: one program's DECL2 witness absent instead of all",
    "decl2size": "same category/detail: the second block is 33 dwords instead of 34",
    "decl2addr": "same category/detail: two band-page addresses across submissions",
    "decl2reset_twoboot": "same verdict: the reset run with an incomplete second boot excluded",
    "decl2bootaddr": "same verdict: a second boot with its own band page excluded from the address check",
}


# ---- the two pre-registered answers ---------------------------------------

@fixture("persist", "STATE_PERSISTED [decl2_persist_map_na]")
def _():
    # THE PREDICTION: fo21 reads fo20's output 0x58bf8000 -> 0x69bf8000.
    return world()


@fixture("reset", "PROGRAM_REDECL_RESET [decl2_reset_map_na]")
def _():
    # THE OPPOSITE: the extra declaration cleared the reads -> fo21 0x69000000,
    # fo7 0x60000000, fo18 0x50000099.
    return world(**RESET)


@fixture("persist_map_same", "STATE_PERSISTED [decl2_persist_map_same]")
def _():
    # fo18 carries a rail whose fragment set equals fo21's (144 quads).
    return world(fo18=[(0x50bf8099, 3952) + FULL,
                       (0x50bf80ff, 144) + FULL + ("lattice",)])


@fixture("persist_map_diff", "STATE_PERSISTED [decl2_persist_map_differs]")
def _():
    return world(fo18=[(0x50bf8099, 3952) + FULL,
                       (0x50bf80ff, 144) + FULL + ("rowband",)])


@fixture("reset_map_same", "PROGRAM_REDECL_RESET [decl2_reset_map_same]")
def _():
    return world(fo21=FO21_RST, fo7=FO7_RST, fo20=FO20_BOX,
                 fo18=[(0x50000099, 3952) + FULL,
                       (0x500000ff, 144) + FULL + ("lattice",)])


@fixture("twoboot", "STATE_PERSISTED [decl2_persist_map_na]")
def _():
    # THE REAL CAPTURE'S SHAPE: boot 1's ring carries the complete cycle
    # (STATE_PERSISTED); boot 2's live console carries the sweep arm's
    # first two draws only (fo21, fo7) on its own surface and its own
    # sequence stream, reading 0x69800000 / 0x60800000. The verdict must
    # judge the complete run and exclude the incomplete one, not let its
    # later draws overwrite the reading.
    log = world()
    log.seq = 40
    log.decl2_addr = "0x97914000"
    log.control()
    log.band("fo21", [(0x69800000, 3952) + FULL,
                      (0x698000ff, 144) + FULL + ("lattice",)],
             phys=SWEEP_PHYS)
    log.control()
    log.band("fo7", [(0x60800000, 3943) + FULL,
                     (0x608000ff, 153) + FULL + ("lattice",)],
             phys=SWEEP_PHYS)
    return log


@fixture("twoboot_reset", "PROGRAM_REDECL_RESET [decl2_reset_map_na]")
def _():
    # The same two-boot shape with the complete run reading the reset
    # state: the exclusion must not depend on which state the ring holds.
    log = world(**RESET)
    log.seq = 40
    log.decl2_addr = "0x97914000"
    log.control()
    log.band("fo21", [(0x69800000, 3952) + FULL,
                      (0x698000ff, 144) + FULL + ("lattice",)],
             phys=SWEEP_PHYS)
    return log


@fixture("bootmix", "INVALID_TEST [invalid_boot_mix]")
def _():
    # TWO complete four-program runs on different boots: the capture holds
    # two measurements and a single verdict cannot say which one it is about.
    log = world()
    log.seq = 40
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], phys=SWEEP_PHYS)
    return log


@fixture("runincomplete", "PARTIAL_MEASUREMENT [partial_run_incomplete]")
def _():
    # Every program has a witness, but no single boot's run drew all four:
    # run A (seq 100..) drew fo21/fo7, run B (seq 40..) drew fo18/fo20.
    log = Log()
    log.control()
    log.band("fo21", BASE["fo21"])
    log.control()
    log.band("fo7", BASE["fo7"])
    log.seq = 40
    log.control()
    log.band("fo18", BASE["fo18"])
    log.control()
    log.band("fo20", BASE["fo20"])
    return log


@fixture("inherited", "STATE_PERSISTED [decl2_persist_map_na]")
def _():
    log = world()
    log.inherit = True
    return log


@fixture("witnessident", "STATE_PERSISTED [decl2_persist_map_na]")
def _():
    log = world()
    log.ident_line = False
    return log


# ---- INCONCLUSIVE: the readings match neither hypothesis ------------------

@fixture("unexpected", "INCONCLUSIVE [decl2_unexpected]")
def _():
    # fo21 minority changes two channels: not a single-channel rail.
    return world(fo21=[(0x69bf8000, 3840) + FULL,
                       (0x69bfffff, 112) + FULL + ("lattice",),
                       (0x69bf80ff, 144) + FULL + ("lattice",)])


@fixture("wrongchannel", "INCONCLUSIVE [decl2_other]")
def _():
    # fo21's G byte is 0x40 instead of 0x80: neither fo20's output nor 0x00.
    return world(fo21=[(0x69bf4000, 4096) + FULL])


@fixture("mixed", "INCONCLUSIVE [decl2_other]")
def _():
    # fo21 persisted but fo7 read 0x60000000: the two transitions disagree.
    return world(fo7=FO7_RST)


@fixture("fo18wrong", "INCONCLUSIVE [decl2_other]")
def _():
    return world(fo18=[(0x50bf80bf, 4096) + FULL])


@fixture("fo20wrong", "INCONCLUSIVE [decl2_other]")
def _():
    return world(fo20=[(0x58bf4000, 4096) + FULL])


# ---- INVALID_TEST: the witness / identity / encoding ----------------------

@fixture("nowitness", "INVALID_TEST [invalid_no_isolate_witness]")
def _():
    log = world()
    log.witness = "none"
    return log


@fixture("garbled", "INVALID_TEST [invalid_no_isolate_witness]")
def _():
    log = world()
    log.witness = "garbled"
    return log


@fixture("missingwitness", "INVALID_TEST [invalid_no_isolate_witness]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], witness=("none" if p == "fo20" else None))
    return log


@fixture("dupwitness", "INVALID_TEST [invalid_duplicate_witness]")
def _():
    # The same program's witness printed with two different heights.
    log = world()
    log.extra.append(log.witness_line("fo21", 1242, 256, 0))
    return log


@fixture("wrongprog", "INVALID_TEST [invalid_isolate_not_carried]")
def _():
    log = world()
    log.witness = "wrongprog"
    return log


@fixture("wrongclip", "INVALID_TEST [invalid_isolate_not_carried]")
def _():
    log = world()
    log.witness = "wrongclip"
    return log


@fixture("wrongfp", "INVALID_TEST [invalid_isolate_not_carried]")
def _():
    log = world()
    log.witness = "wrongfp"
    return log


@fixture("wrongmrt", "INVALID_TEST [invalid_isolate_not_carried]")
def _():
    log = world()
    log.witness = "wrongmrt"
    return log


@fixture("wrongswap", "INVALID_TEST [invalid_swap_not_carried]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], witness=("wrongswap" if p == "fo21" else None))
    return log


@fixture("wrongheight", "INVALID_TEST [invalid_not_same_height]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], witness=("wrongheight" if p == "fo18" else None))
    return log


@fixture("noident", "INVALID_TEST [invalid_wrong_image]")
def _():
    log = Log()
    log.ident_line = False
    log.witness = "none"
    log.decl2 = "none"
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], band_line=False)
    return log


@fixture("b702image", "INVALID_TEST [invalid_wrong_image]")
def _():
    log = Log(build="b702")
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p])
    return log


@fixture("noredirect", "INVALID_TEST [invalid_no_redirect]")
def _():
    log = world()
    log.redirect = False
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p])
    return log


@fixture("wrongseq", "INVALID_TEST [invalid_seq_mismatch]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo20":
            log.band(p, BASE[p], seq_override=999)
        else:
            log.band(p, BASE[p])
    return log


@fixture("nobbox", "INVALID_TEST [invalid_no_bbox]")
def _():
    return world(bbox=False)


@fixture("wrongtarget", "INVALID_TEST [invalid_misattributed]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist_phys=OTHER_PHYS if p == "fo20" else None)
    return log


@fixture("misattributed", "INVALID_TEST [invalid_misattributed]")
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


@fixture("noenc", "PARTIAL_MEASUREMENT [partial_no_encoding_evidence]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], band_line=False)
    return log


@fixture("encoding", "INVALID_TEST [invalid_register_encoding]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], enc=(2, 3, 4) if p == "fo21" else None)
    return log


@fixture("constdenc", "INVALID_TEST [invalid_register_encoding]")
def _():
    log = world()
    for i, ln in enumerate(log.lines):
        if ("b703b DECL2 " in ln and
                "prog ca_uber_fragment_lp0_cp0_fo20 " in ln):
            log.lines[i] = ln.replace(W20[1], "0x20244004")
            break
    return log


@fixture("constbenc", "INVALID_TEST [invalid_register_encoding]")
def _():
    log = world()
    for i, ln in enumerate(log.lines):
        if "b699 CONSTB " in ln:
            log.lines[i] = ln.replace(W18IMM, "0x3f800000")
            break
    return log


@fixture("category", "INVALID_TEST [invalid_category_encoding]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], cat=(1, 1, 1) if p == "fo21" else None)
    return log


@fixture("wrongvalue", "INVALID_TEST [invalid_wrong_value]")
def _():
    # fo21's box carries fo6's marker 0x40 instead of its own 0x69.
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo21":
            log.band(p, [(0x40bf8000, 3952) + FULL,
                         (0x40bf80ff, 144) + FULL + ("lattice",)])
        else:
            log.band(p, BASE[p])
    return log


@fixture("dupmarker", "INVALID_TEST [invalid_duplicate_marker]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo20":
            log.band(p, [(0x50bf8099, 4096) + FULL])
        else:
            log.band(p, BASE[p])
    return log


@fixture("norowhist", "INVALID_TEST [invalid_no_rowhist]")
def _():
    log = Log()
    log.rowhist = False
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p])
    return log


@fixture("rowhistmismatch", "INVALID_TEST [invalid_rowhist_mismatch]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo21":
            log.band(p, FO21_REF, corrupt=0x69bf80ff)
        else:
            log.band(p, BASE[p])
    return log


@fixture("rowhistshort", "INVALID_TEST [invalid_rowhist_mismatch]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        if p == "fo21":
            log.band(p, FO21_REF, short=0x69bf80ff)
        else:
            log.band(p, BASE[p])
    return log


# ---- PARTIAL_MEASUREMENT --------------------------------------------------

@fixture("nohist", "PARTIAL_MEASUREMENT [partial_no_histogram]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=False)
    return log


@fixture("missingprog", "PARTIAL_MEASUREMENT [partial_missing_program]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=(p != "fo20"))
    return log


@fixture("noband", "PARTIAL_MEASUREMENT [partial_no_band]")
def _():
    log = Log()
    log.control()
    return log


@fixture("incompleteread", "PARTIAL_MEASUREMENT [partial_readback_incomplete]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], changed=(2048 if p == "fo20" else None))
    return log


# ---- GPU_FAILURE ----------------------------------------------------------

@fixture("refused", "GPU_FAILURE [gpu_band_refused]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], refused=(p == "fo7"))
    return log


@fixture("noretire", "GPU_FAILURE [gpu_no_retire]")
def _():
    log = Log()
    for p in log.cycle:
        log.control(landed=3)
        log.band(p, BASE[p], landed=3)
    return log


@fixture("empty", "GPU_FAILURE [gpu_no_capture]")
def _():
    return ""


@fixture("nocapture", "GPU_FAILURE [gpu_no_capture]")
def _():
    log = world()
    log.captured = False
    return log


@fixture("geometry", "GPU_FAILURE [gpu_geometry_regressed]")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, [(0x69000000, 0) + FULL])
    return log


@fixture("nolog", "INVALID_TEST [invalid_no_log]")
def _():
    return None


# ---- b703b's own precondition: the second declaration ----------------------

@fixture("decl2none", "INVALID_TEST [invalid_no_decl2_witness]")
def _():
    # The b703a stream wearing b703b's identity: no DECL2 witness at all.
    log = world()
    log.decl2 = "none"
    return log


@fixture("decl2partial", "INVALID_TEST [invalid_no_decl2_witness]")
def _():
    # Three of four programs carry the DECL2 witness; fo20 does not.
    log = world()
    log.decl2 = "partial"
    return log


@fixture("decl2size", "INVALID_TEST [invalid_decl2_size]")
def _():
    # The second block is 33 dwords, not 34: not the identical declaration.
    log = world()
    log.decl2 = "size"
    return log


@fixture("decl2addr", "INVALID_TEST [invalid_decl2_addr]")
def _():
    # fo18's declaration names another band page than the other programs.
    log = world()
    log.decl2 = "addr"
    return log


@fixture("decl2reset", "PROGRAM_REDECL_RESET [decl2_reset_map_na]")
def _():
    # THE OPPOSITE OF THE PREDICTION: the extra declaration cleared the reads.
    return world(**RESET)


@fixture("decl2reset_twoboot", "PROGRAM_REDECL_RESET [decl2_reset_map_na]")
def _():
    # The same two-boot shape with the complete run reading the reset state.
    log = world(**RESET)
    log.seq = 40
    log.decl2_addr = "0x97914000"
    log.control()
    log.band("fo21", [(0x69800000, 3952) + FULL,
                      (0x698000ff, 144) + FULL + ("lattice",)],
             phys=SWEEP_PHYS)
    return log


@fixture("decl2bootaddr", "STATE_PERSISTED [decl2_persist_map_na]")
def _():
    # THE SHAPE THE FIRST REAL CAPTURE HAD: boot 1's ring carries the complete
    # cycle with band page 0x97913000; boot 2's live console carries an
    # incomplete run with ITS OWN band page 0x97914000. The address check is
    # within the judged run only, so the second boot's page must not refuse a
    # correct boot as invalid_decl2_addr.
    log = world()
    log.seq = 40
    log.decl2_addr = "0x97914000"
    log.control()
    log.band("fo21", [(0x69800000, 3952) + FULL,
                      (0x698000ff, 144) + FULL + ("lattice",)],
             phys=SWEEP_PHYS)
    return log


def run(name):
    fn, expect = FIXTURES[name]
    path = os.path.join(OUT, "b703bfx-%s-cycle.log" % name)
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
        [os.path.join(ROOT, "tools", "b703b-verdict.sh"), "b703bfx-%s" % name],
        capture_output=True, text=True)
    lines = [l for l in res.stdout.splitlines() if l.startswith("VERDICT:")]
    toks = []
    for l in lines:
        w = l.split()
        cat = w[1] if len(w) > 1 else ""
        det = w[2].strip("[]") if len(w) > 2 else ""
        toks.append("%s [%s]" % (cat, det))
    return toks, expect, res.stdout.strip()


def main(argv):
    keep = "--keep" in argv
    print("%-18s %-6s %-52s %s" % ("FIXTURE", "LINES", "VERDICT", "EXPECTED"))
    print("-" * 132)
    fail = 0
    seen = {}
    for name in FIXTURES:
        tokens, expect, raw = run(name)
        if len(tokens) != 1:
            print("%-18s %-6d %-52s %s" % (name, len(tokens),
                                           ",".join(tokens) or "NONE", expect))
            print("   !! NOT EXCLUSIVE -- %d verdict lines" % len(tokens))
            fail += 1
            continue
        tok = tokens[0]
        ok = (tok == expect)
        print("%-18s %-6s %-52s %s%s" % (name, 1, tok, expect,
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
            path = os.path.join(OUT, "b703bfx-%s-cycle.log" % name)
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
