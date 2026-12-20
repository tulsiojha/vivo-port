#!/usr/bin/env python3
"""b692-fixtures.py -- prove the b692 harness before spending a boot on it.

    tools/b692-fixtures.py            build the fixtures, run the verdict, report
    tools/b692-fixtures.py --keep     leave out/b692fx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite -- b679's through b691's all did. b692 gets the
same treatment: every token reachable, every guard made to fire, and no two
fixtures sharing a verdict unless sharing is the point.

WHAT b692 ASKS. b691 (docs/11 7.254) measured the echo: strips 0 and 1 echoed
their own constant blocks (0xff80ec3e, 0xff803b7b) but strips 2 and 3 -- draws
3 and 4 of a pass -- echoed 0xff803b7b, strip 1's block. So the FS read
UV[1]'s block for the last two draws of a pass. b692 reads the CPU page at
the offset the FS const load names, just before the surface submission:

  b692 PAGE band WxH strip K off O cpu 0x.. 0x.. 0x.. 0x.. want 0x.. 0x..

  * page == own UV for every strip, echo == own for every strip -> rot_own
  * echo stale (positional or prev), page own for every strip  -> rot_stale
  * echo stale, page own for strips 0,1 and page == strip 1's UV
    for strips 2,3                                              -> page_stale_echo_stale
  * every strip == 0xffbf8040 (the static kFsConst block)       -> echo_kfsconst
  * anything else                                               -> page_wrong
  * a draw that painted all 4096 fragments                     -> echo_unclipped
  * clipped, right value, wrong columns                        -> echo_bbox_shifted
  * a strip not drawn at all                                   -> partial_strip_incomplete
  * 2048 or 0 changed, two values, missing histogram           -> refusals
  * a witness naming another program/words/strip/uv/pred       -> refusals
  * a page line with a wrong want, off, c0.z, missing, garbled -> refusals
  * a missing control histogram                                -> refusal

THE CONTROL. Each drawSurface() call submits a control draw and then the
surface draw from the same drawPrepare() and const page. The b692 verdict
reports the control's shape as CTL=own|strip1|kfsconst|other beside the
band's answer; three fixtures below pin each shape.

THE VALUES ARE FIXTURE VALUES, NOT MEASUREMENTS. The UV table, echo table
and c0.z are the driver's own constants (b690's table, b691's echo).

Each fixture is written as out/b692fx-<name>-cycle.log and read by
tools/b693-verdict.sh <name>, i.e. through the same entry point a real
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

IDENT = {t: ir3.build(t)["ident"] for t in ("b690", "b691", "b692")}
COPYCONST = ir3.build("b692")["copyconst"]
OP1, OP2 = COPYCONST[0], COPYCONST[1]

PHYS = "0x95a7a000"
CTL_PHYS = "0x91ba2000"

# b690's UV table, unchanged; echo = 0xff000000|R<<16|G<<8|B
U = [0x3e77c157, 0x3ef78c93, 0x39d310e7, 0x3e77c157]
V = [0x3f6ccfc5, 0x3e6dae60, 0x3e6dae60, 0x3f2b4dea]
ECHO = [0xff80ec3e, 0xff803b7b, 0xff803b00, 0xff80ab3e]
C0Z = 0x3f010000
K = 0xffbf8040          # the static kFsConst block
SIZES = ["1242x512", "1242x256", "1242x512", "1242x256"]


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b692"):
        self.build = build
        self.lines = []
        self.seq = 100
        self.captured = True
        self.ident = IDENT[build]
        self.bbox = True        # False drops the bbox lines
        self.ident_line = True  # False drops the one-shot identity lines
        self.witness = True     # False drops the per-draw witness lines
        self.page_lines = True  # False drops the per-draw PAGE lines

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

    def band(self, strip=0, top=None, landed=4, changed=None, hist=True,
             ctl_hist=True, ctl=None, band_line=True, refused=False,
             phys=None, hist_phys=None, hist_box=64, seq_override=None,
             wit=True, wop=None, wprog=None, wstrip=None, wscx=None,
             wscw=None, wuvu=None, wuvv=None, wc0z=None, wpred=None,
             size=None, page=True, pc0=None, pc1=None, pc2=None, pc3=None,
             poff=None, pstrip=None, pwant=None, psize=None,
             page_garbled=False):
        if refused:
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 REFUSED by "
                "drawSurface -- the reason is the line above this one")
            return self
        s0 = self.seq
        s1 = s0 + 2
        self.seq = s1
        phys = phys or PHYS
        if size is None:
            size = SIZES[strip % 4]
        pred = ECHO[strip % 4]
        if ctl is None:
            ctl = pred
        if top is None:
            top = [(pred, 1024, 0, 63, 16 * strip, 16 * strip + 15)]
        if changed is None:
            changed = sum(t[1] for t in top) if landed == 4 else 0
        if band_line:
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b634 BAND 1242x512 strip %u uv 0x%08x "
                "0x%08x prog ca_uber_fragment_lp0_cp0_fo13 op 0x%08x 0x%08x "
                "-- the echo: c0 -> colour, no texel"
                % (strip, U[strip % 4], V[strip % 4], OP1, OP2))
        if wit and self.witness and self.build == "b690":
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b690 PERMUTE band 1242x512 "
                "prog ca_uber_fragment_lp0_cp0_fo1 op 0x00000000 0x20244004 "
                "surf 0x95a7a000 strip 0 scx 0 scw 16 texel 300,2042 "
                "uv 0x3e77c157 0x3f6ccfc5 pred 0xa5a5a5a5")
        elif wit and self.witness:
            wop = wop if wop else (OP1, OP2)
            wprog = wprog if wprog else "ca_uber_fragment_lp0_cp0_fo13"
            wstrip = strip if wstrip is None else wstrip
            wscx = 16 * strip if wscx is None else wscx
            wscw = 16 if wscw is None else wscw
            wuvu = U[strip % 4] if wuvu is None else wuvu
            wuvv = V[strip % 4] if wuvv is None else wuvv
            wc0z = C0Z if wc0z is None else wc0z
            wpred = pred if wpred is None else wpred
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b691 ECHO band %s prog %s "
                "op 0x%08x 0x%08x strip %u scx %u scw %u "
                "uv 0x%08x 0x%08x c0z 0x%08x pred 0x%08x"
                % (size, wprog, wop[0], wop[1], wstrip, wscx, wscw,
                   wuvu, wuvv, wc0z, wpred))
        if ctl_hist:
            self._hist("control", s0, CTL_PHYS,
                       [(ctl, 1024, 0, 63, 16 * strip, 16 * strip + 15)],
                       hist_box)
        # b692: the page readback, printed after the control retired and
        # before the surface submission
        if page and self.page_lines and self.build == "b692":
            pstrip = strip if pstrip is None else pstrip
            # b693: the legal offset is the strip's own slot
            if poff is None:
                poff = 512 + 128 * pstrip
            psize = size if psize is None else psize
            if pc0 is None:
                pc0 = U[pstrip % 4]
            if pc1 is None:
                pc1 = V[pstrip % 4]
            pc2 = C0Z if pc2 is None else pc2
            pc3 = 0x3f800000 if pc3 is None else pc3
            if pwant is None:
                pwant = (U[pstrip % 4], V[pstrip % 4])
            if page_garbled:
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b692 PAGE band %s strip %u off %u "
                    "cpu 0x%08x 0x%08x 0x%08x 0x%08x w"
                    % (psize, pstrip, poff, pc0, pc1, pc2, pc3))
            else:
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b692 PAGE band %s strip %u off %u "
                    "cpu 0x%08x 0x%08x 0x%08x 0x%08x want 0x%08x 0x%08x"
                    % (psize, pstrip, poff, pc0, pc1, pc2, pc3,
                       pwant[0], pwant[1]))
        if hist:
            hs = s0 + 1 if seq_override is None else seq_override
            self._hist("surface", hs, hist_phys or phys, top, hist_box)
        first = top[0][0] if top else 0
        self.lines.append(
            "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys %s "
            "landed %u changed %u/4096 first 0x%08x rows 0..63 cols 0..63 "
            "outside 1 us 41286 lock 1 waited 0 band %s seq %u..%u "
            "prog ca_uber_fragment_lp0_cp0_fo13"
            % (phys, landed, changed, first, size, s0, s1))
        return self

    def _hist(self, what, seq, tgt, top, box):
        slots = list(top[:4])
        other = sum(t[1] for t in top[4:])
        while len(slots) < 4:
            slots.append((0x00000000, 0, 0, 0, 0, 0))
        ndistinct = len([t for t in top[:4] if t[1] > 0])
        seen = sum(t[1] for t in top)
        fmt = ("OP2 GPU8916 F4b: %s histogram: %u distinct in %u "
               "changed -- " + " ".join(["0x%08x x%u"] * 4) +
               " other %u seq %u box %u tgt %s mark 0")
        self.lines.append(fmt % ((what, ndistinct, seen) +
                                 tuple(v for sl in slots for v in sl[:2]) +
                                 (other, seq, box, tgt)))
        if self.bbox:
            bfmt = ("OP2 GPU8916 F4b: %s bbox seq %u -- " +
                    " ".join(["0x%08x/%u/r%u-%u/c%u-%u"] * 4))
            self.lines.append(bfmt % ((what, seq) +
                                      tuple(v for sl in slots for v in sl)))

    def text(self):
        out = []
        if self.build == "b692":
            if self.ident_line:
                out.append(
                    "OP2 GPU8916 F4b-2b: b691 ECHO -- the band runs fo13 "
                    "(kIr3CopyConst, mov r0<-c0): the colour IS the c0 block "
                    "the FS read; same strips, scissor and UV table as b690")
                out.append(
                    "OP2 GPU8916 F4b-2b: b692 PAGE -- the b691 echo plus the "
                    "CPU page at the FS load's own offset, read before the "
                    "surface submission: the page says whether the block "
                    "was stale before the GPU saw it")
        elif self.build == "b691":
            if self.ident_line:
                out.append(
                    "OP2 GPU8916 F4b-2b: b691 ECHO -- the band runs fo13 "
                    "(kIr3CopyConst, mov r0<-c0): the colour IS the c0 block "
                    "the FS read; same strips, scissor and UV table as b690")
        else:
            out.append(
                "OP2 GPU8916 F4b-2b: b690 PERMUTE -- the band runs fo1 "
                "(kIr3SamTex, UV = c0.xy) with the CLIENT'S SURFACE as "
                "mip[0]; four constant-UV draws each paint one 16-column "
                "strip of the box, scissored by scx = 16*strip, sampling a "
                "PERMUTED strip table: strip 0 -> 0xa5a5a5a5, strip 1 -> "
                "0xc3c3c3c3, strip 2 -> 0xd8d8d8d8, strip 3 -> 0x5a5a5a5a")
        out += self.lines
        if self.captured:
            out.append("=== captured 1048576 bytes ===")
        return "\n".join(out) + "\n"


def ramp(n=8, bbox=True, ctl=None, **kw):
    """n band draws cycling strips 0,1,2,3,0,1,2,3."""
    log = Log()
    log.bbox = bbox
    for i in range(n):
        log.control()
        log.band(strip=i % 4, ctl=ctl, **kw)
    return log


FIXTURES = {}
ALLOW_DUP = {
    "ctl_strip1": "same finding: rot_own, control echoes strip 1's block",
    "ctl_kfsconst": "same finding: rot_own, control echoes the static block",
    "ctl_other": "same finding: rot_own, control echoes an unknown dword",
    "fresh_stale_prev": "same finding: rot_stale, one-behind echo",
    "page_wrong2": "same finding: page_wrong, echo own but page stale",
    "alpha0": "same finding: rot_own, c0.w clamps the alpha byte to 0x00",
    "alphabad": "same finding: page_wrong, alpha byte is not the block's c0.w",
    "wrong": "same finding: page_wrong, echo wrong on one strip",
    "wrongprog": "same refusal: the program name is not fo13",
    "badscx": "same refusal: the witness scissor origin is not 16*strip",
    "baduv": "same refusal: the witness UV words are not the strip's",
    "badpagewant": "same refusal: the page line's want is not the strip's UV",
    "badpageoff": "same refusal: the page line's offset is not 0 or 128",
    "badpagec0z": "same refusal: the page line's c0.z is not the witness's",
    "pagegarbled": "same refusal: a PAGE line that does not parse",
    "b691image": "same refusal: the previous build judged by this script",
    "b690image": "same refusal: the earlier build judged by this script",
    "nocapture": "same refusal: cut short instead of empty",
    "tailgarbled": "same finding: rot_stale, last band garbled",
    "tailgarbled_ramp": "same finding: rot_own, last band line garbled",
    "ambigpair": "same refusal: the band size cannot choose the alignment",
    "nopagepair": "same refusal: a PAGE line lost",
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the answers b692 can give -------------------------------------------

@fixture("ramp", "rot_own")
def _():
    # the page is fresh and the FS reads it for every strip
    return ramp(8)


@fixture("ctl_strip1", "rot_own")
def _():
    # the b690/b691 control shape: the band is fresh but the control echoes
    # strip 1's block in all 8 reps
    return ramp(8, ctl=ECHO[1])


@fixture("ctl_kfsconst", "rot_own")
def _():
    return ramp(8, ctl=K)


@fixture("ctl_other", "rot_own")
def _():
    return ramp(8, ctl=0x12345678)


@fixture("alpha0", "rot_own")
def _():
    # b693: the slot's c0.w is uninitialised page memory (drawPrepare writes
    # c0.x/y/z only). Where c0.w clamps to 0 the echo's alpha byte is 0x00,
    # where it clamps to 1 it is 0xff. The echo is still the strip's own
    # block: RGB from its UV/c0.z and alpha from its own c0.w.
    W = [0xc770b65b, 0x7f069045, 0x63afbe38, 0xc0a30265]
    E = [0x0080ec3e, 0xff803b7b, 0xff803b00, 0x0080ab3e]
    log = Log()
    for i in range(8):
        k = i % 4
        log.control()
        log.band(strip=k, pc3=W[k], ctl=E[k],
                 top=[(E[k], 1024, 0, 63, 16 * k, 16 * k + 15)])
    return log


def stale_echo_ctl(log, pattern):
    """8 draws, controls first, echo pattern as in stale_echo."""
    for i in range(8):
        log.control()
        k = i % 4
        if pattern == "positional":
            if k in (2, 3):
                log.band(strip=k, ctl=ECHO[1],
                         top=[(ECHO[1], 1024, 0, 63, 16 * k, 16 * k + 15)])
            else:
                log.band(strip=k)
        else:
            if k == 2:
                log.band(strip=2, top=[(ECHO[1], 1024, 0, 63, 32, 47)])
            elif k == 3:
                log.band(strip=3, top=[(ECHO[2], 1024, 0, 63, 48, 63)])
            else:
                log.band(strip=k)


@fixture("fresh_stale", "rot_stale")
def _():
    # THE PREDICTION from b691 if the write lands and the delivery is stale:
    # page holds every strip's own UV, echo still reads strip 1's block for
    # strips 2 and 3.
    log = Log()
    stale_echo_ctl(log, "positional")
    return log


@fixture("fresh_stale", "rot_stale")
def _():
    # THE PREDICTION from b691 if the write lands and the delivery is stale:
    # page holds every strip's own UV, echo still reads strip 1's block for
    # strips 2 and 3.
    log = Log()
    stale_echo_ctl(log, "positional")
    return log


@fixture("fresh_stale_prev", "rot_stale")
def _():
    log = Log()
    stale_echo_ctl(log, "prev")
    return log


@fixture("page_stale", "page_stale_echo_stale")
def _():
    # THE OTHER FAMILY: the page itself holds strip 1's UV for strips 2 and 3
    # when their surfaces are submitted; the echo reads what the page holds.
    log = Log()
    for i in range(8):
        log.control()
        k = i % 4
        if k in (2, 3):
            log.band(strip=k, ctl=ECHO[1], pc0=U[1], pc1=V[1],
                     top=[(ECHO[1], 1024, 0, 63, 16 * k, 16 * k + 15)])
        else:
            log.band(strip=k)
    return log


@fixture("kfsconst", "echo_kfsconst")
def _():
    # every strip echoes the static kFsConst block (page own, but the FS
    # read the direct load)
    log = Log()
    for i in range(8):
        log.control()
        k = i % 4
        log.band(strip=k, ctl=K, top=[(K, 1024, 0, 63, 16 * k, 16 * k + 15)])
    return log


@fixture("page_wrong1", "page_wrong")
def _():
    # echo stale positional, but the page is mixed: strip 2 holds its own
    # UV, strip 3 holds strip 1's -- neither family
    log = Log()
    for i in range(8):
        log.control()
        k = i % 4
        if k == 2:
            log.band(strip=2, ctl=ECHO[1],
                     top=[(ECHO[1], 1024, 0, 63, 32, 47)])
        elif k == 3:
            log.band(strip=3, ctl=ECHO[1], pc0=U[1], pc1=V[1],
                     top=[(ECHO[1], 1024, 0, 63, 48, 63)])
        else:
            log.band(strip=k)
    return log


@fixture("alphabad", "page_wrong")
def _():
    # the echo's alpha byte is 0x00 while the page's c0.w is 1.0 (0xff):
    # the echo is not the echo of the block the page holds
    log = Log()
    for i in range(4):
        k = i % 4
        log.control()
        if k == 0:
            log.band(strip=k, pc3=0x3f800000, ctl=0x0080ec3e,
                     top=[(0x0080ec3e, 1024, 0, 63, 0, 15)])
        else:
            log.band(strip=k)
    return log


@fixture("page_wrong2", "page_wrong")
def _():
    # the echo is own for every strip but the page for strips 2 and 3 holds
    # strip 1's UV: the page says stale and the echo says fresh -- neither
    # family
    log = Log()
    for i in range(8):
        log.control()
        k = i % 4
        if k in (2, 3):
            log.band(strip=k, pc0=U[1], pc1=V[1])
        else:
            log.band(strip=k)
    return log


@fixture("wrong", "page_wrong")
def _():
    # strip 1 echoes a dword that is neither its own, strip 1's (it IS strip
    # 1) nor the static block
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, top=[(0x11111111, 1024, 0, 63, 16, 31)])
        else:
            log.band(strip=i % 4)
    return log


@fixture("unclipped", "echo_unclipped")
def _():
    log = Log()
    for i in range(4):
        log.control()
        log.band(strip=i % 4, top=[(ECHO[i % 4], 4096, 0, 63, 0, 63)])
    return log


@fixture("shifted", "echo_bbox_shifted")
def _():
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, top=[(ECHO[1], 1024, 0, 63, 0, 15)])
        else:
            log.band(strip=i % 4)
    return log


@fixture("short", "partial_echo_box")
def _():
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, top=[(ECHO[1], 2048, 0, 63, 0, 31)])
        else:
            log.band(strip=i % 4)
    return log


@fixture("mixed", "partial_echo_mixed")
def _():
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, top=[(ECHO[1], 512, 0, 63, 16, 23),
                                   (K, 512, 0, 63, 24, 31)])
        else:
            log.band(strip=i % 4)
    return log


@fixture("incomplete", "partial_strip_incomplete")
def _():
    log = Log()
    for i in range(2):
        log.control()
        log.band(strip=i)
    return log


# ---- the witness: the precondition of the whole boot ---------------------

@fixture("nowitness", "invalid_no_echo_witness")
def _():
    return ramp(4, wit=False)


@fixture("nopage", "invalid_no_page")
def _():
    # the identity lines and the echo witnesses are there, the PAGE lines
    # are not
    log = Log()
    log.page_lines = False
    for i in range(4):
        log.control()
        log.band(strip=i % 4)
    return log


@fixture("pagegarbled", "invalid_no_page")
def _():
    log = Log()
    for i in range(4):
        log.control()
        log.band(strip=i % 4, page_garbled=(i == 1))
    return log


@fixture("wrongop", "invalid_echo_not_carried")
def _():
    return ramp(4, wop=(0x00000000, 0x20244004))


@fixture("wrongprog", "invalid_echo_not_carried")
def _():
    return ramp(4, wprog="ca_uber_fragment_lp0_cp0_fo1")


@fixture("badstrip", "invalid_strip_table")
def _():
    return ramp(4, wstrip=4)


@fixture("badscx", "invalid_strip_table")
def _():
    return ramp(4, wscx=16)


@fixture("baduv", "invalid_strip_table")
def _():
    return ramp(4, wuvu=0x3e77c157, wuvv=0x3f6ccfc5)


@fixture("badpred", "invalid_prediction")
def _():
    return ramp(4, wpred=0x11111111)


@fixture("badpagewant", "invalid_page_line")
def _():
    # the page line on a strip-1 draw names strip 0's UV as its want
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, pwant=(U[0], V[0]))
        else:
            log.band(strip=i % 4)
    return log


@fixture("badpageoff", "invalid_page_line")
def _():
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, poff=64)
        else:
            log.band(strip=i % 4)
    return log


@fixture("badpagec0z", "invalid_page_line")
def _():
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, pc2=0x3e800000)
        else:
            log.band(strip=i % 4)
    return log


@fixture("noident", "invalid_wrong_image")
def _():
    log = Log()
    log.page_lines = False
    log.ident_line = False
    for i in range(4):
        log.control()
        log.band(strip=i % 4, wit=False)
    return log


@fixture("b691image", "invalid_wrong_image")
def _():
    log = Log(build="b691")
    log.control()
    log.band()
    return log


@fixture("b690image", "invalid_wrong_image")
def _():
    log = Log(build="b690")
    log.control()
    log.band()
    return log


# ---- refusals: the measurement is not there -----------------------------

@fixture("shiftedpair", "invalid_pairing")
def _():
    log = Log()
    for i, sz in enumerate(("1242x512", "1242x256", "1242x512", "1242x256")):
        log.control()
        log.band(strip=i % 4, size=sz)
    for i, ln in enumerate(log.lines):
        if "b587 M3 surface 2 box 64" in ln and "seq 104..106" in ln:
            log.lines[i] = (
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys "
                "0x95a7a000 landed 4 changed 1024/4096 first 0x40404040 "
                "rows 0..63 cols 0..63 outside 1 us 23006 loSkR1BRwAiPeI T: "
                "padd 15242o2d6 ps=qx2163e.d85  rarg")
    return log


@fixture("nopagepair", "invalid_pairing")
def _():
    # one PAGE line lost: 4 witnesses, 3 page lines
    log = Log()
    for i in range(4):
        log.control()
        log.band(strip=i % 4, page=(i != 2))
    return log


@fixture("pagestrip", "invalid_pairing")
def _():
    # a PAGE line naming another strip than its witness (but a legal line
    # for that strip: want is that strip's own UV)
    log = Log()
    for i in range(4):
        log.control()
        if i == 1:
            log.band(strip=1, pstrip=2)
        else:
            log.band(strip=i % 4)
    return log


def garble_last_band(log):
    for i in range(len(log.lines) - 1, -1, -1):
        if "b587 M3 surface 2 box 64" in log.lines[i]:
            log.lines[i] = (
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys "
                "0x95a7a000 landed 4 changed 1024/4096 first 0xffab12cd "
                "UoEs_F.TA6_ BoRs S4A.K6  c=uxs9d0 1e 0sl4=0x 9o0kf1fwaited 0 "
                "band 1> 4xx950 fef 290..2-2 pxo19 04_3b4r_frag e> txl105c7201fo1")
            return log
    return log


@fixture("tailgarbled", "rot_stale")
def _():
    log = Log()
    stale_echo_ctl(log, "positional")
    return garble_last_band(log)


@fixture("tailgarbled_ramp", "rot_own")
def _():
    log = Log()
    for i in range(8):
        log.control()
        log.band(strip=i % 4)
    return garble_last_band(log)


@fixture("ambigpair", "invalid_pairing")
def _():
    log = Log()
    for i in range(4):
        log.control()
        log.band(strip=i % 4, size="1242x512")
    return garble_last_band(log)


@fixture("nohist", "partial_no_histogram")
def _():
    return ramp(4, hist=False)


@fixture("noctl", "partial_no_control_histogram")
def _():
    return ramp(4, ctl_hist=False)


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
    path = os.path.join(OUT, "b692fx-%s-cycle.log" % name)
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
        [os.path.join(ROOT, "tools", "b693-verdict.sh"), "b692fx-%s" % name],
        capture_output=True, text=True)
    lines = [l for l in res.stdout.splitlines() if l.startswith("VERDICT:")]
    tokens = [l.split()[1] for l in lines]
    return tokens, expect, res.stdout.strip()


def main(argv):
    keep = "--keep" in argv
    print("%-18s %-6s %-34s %s" % ("FIXTURE", "LINES", "VERDICT", "EXPECTED"))
    print("-" * 100)
    fail = 0
    seen = {}
    for name in FIXTURES:
        tokens, expect, raw = run(name)
        if len(tokens) != 1:
            print("%-18s %-6d %-34s %s" % (name, len(tokens),
                                           ",".join(tokens) or "NONE", expect))
            print("   !! NOT EXCLUSIVE -- %d verdict lines" % len(tokens))
            fail += 1
            continue
        tok = tokens[0]
        ok = (tok == expect)
        print("%-18s %-6s %-34s %s%s" % (name, 1, tok, expect,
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
            path = os.path.join(OUT, "b692fx-%s-cycle.log" % name)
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
