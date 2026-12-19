#!/usr/bin/env python3
"""b688-fixtures.py -- prove the b688 harness before spending a boot on it.

    tools/b688-fixtures.py            build the fixtures, run the verdict, report
    tools/b688-fixtures.py --keep     leave out/b688fx-* on disk

WHY THIS EXISTS. Every verdict harness in this project has had a defect found
by its own synthetic suite -- b679's, b680's, b681/b683's, b684's, b685's,
b686's and b687's all did. b688 gets the same treatment: every token
reachable, every guard made to fire, and no two fixtures sharing a verdict
unless sharing is the point.

WHAT b688 ADDS THAT CAN GO WRONG.

b687 proved the client's surface below row 512 is a uniform field (all
0x40404040), so the scan could not name two different texels and the UV was
not discriminated. b688 makes the subject non-uniform: the driver writes
0x5a5a5a5a at one texel in probe 2's third and 0xa5a5a5a5 at one texel in
probe 3's third (probe 1 keeps the surface's own 0x40404040), flushes the
lines to coherency, and lets the b687 scan find them.

  * the markers were not placed / not found (`notdisc`) -- distinct 0
    everywhere: REFUSE uv_not_discriminated, the UV is untested;
  * a probe says distinct 1 but its prediction is not the marker its probe
    owns (`badmarker`, `markerswap`) -- REFUSE invalid_marker_missing: the
    distinct reading is not the subject the driver wrote;
  * the stream did not carry the sampler program or the client surface
    (`nowitness`, `wrongop`, `wrongprog`, `nosurf`, `badprobe`, `mismatch`);
  * every box equals its own probe's marker dword (`honoured`);
  * every box is one dword despite distinct preds (`ignored`);
  * every box wrong (`wrong`, `pagec`), some right some wrong (`partial`);
  * no non-zero texel (`degenerate`); box not one dword over 4096 (`mixed`,
    `short`).

THE WITNESS LINE IS THE PRECONDITION: it must be present AND carry the two
instruction dwords `tools/ir3.py samtex b688` prints, the program name fo1, a
surface address equal to the draw's target, and a probe index in 1..3.

THE VALUES ARE FIXTURE VALUES, NOT MEASUREMENTS. No boot has yet returned a
marker texel from the sampler; the marker dwords are the driver's own
constants (A306_B688_MARK1/MARK2) and the surface dword is b687's measured
0x40404040, chosen so prediction, measured box and page C (0xff80xxxx) are
distinguishable dwords. `honoured` therefore asserts the verdict's
bookkeeping, and is labelled so.

Each fixture is written as out/b688fx-<name>-cycle.log and read by
tools/b688-verdict.sh <name>, i.e. through the same entry point a real capture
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

IDENT = {t: ir3.build(t)["ident"] for t in ("b686", "b687", "b688")}
CYCLE = {t: ir3.build(t)["cycle"] for t in ("b686", "b687", "b688")}
SAMTEX = ir3.build("b688")["samtex"]
OP1, OP2 = SAMTEX[0], SAMTEX[1]

PHYS = "0x95a6c000"
OTHER_PHYS = "0x978f6000"
FULL = (0, 63, 0, 63)

# b687's measured surface dword below row 512 (probe 1's texel).
PRED = 0x40404040
# the two marker dwords the driver writes (A306_B688_MARK1 / MARK2).
MARK1 = 0x5a5a5a5a
MARK2 = 0xa5a5a5a5
# a page C texel: A=0xff, B=0x80 -- distinguishable from PRED at a glance.
PAGEC = 0xff801234
UVU = 0x3f19999a
UVV = 0x3f333333

TOP0 = [(PRED, 4096) + FULL]


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b688"):
        self.build = build
        self.lines = []
        self.seq = 100
        self.captured = True
        self.ident = IDENT[build]
        self.cycle = CYCLE[build]
        self.bbox = True        # False drops the bbox line
        self.ident_line = True  # False drops the one-shot identity line
        self.witness = True     # False drops the per-draw witness lines

    def band(self, top=None, landed=4, changed=None, hist=True, band_line=True,
             refused=False, phys=None, hist_phys=None, hist_box=64,
             seq_override=None, probe=1, tx=100, ty=600, scan=1, pred=PRED,
             distinct=0, uv=(UVU, UVV), surf=None, wit=True,
             wop=None, wprog=None, wsurf=None, wprobe=None,
             size="1242x512"):
        if refused:
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 REFUSED by "
                "drawSurface -- the reason is the line above this one")
            return self
        s0 = self.seq
        s1 = s0 + 2
        self.seq = s1
        phys = phys or PHYS
        surf = surf or phys
        top = TOP0 if top is None else top
        if changed is None:
            changed = sum(t[1] for t in top) if landed == 4 else 0
        if band_line:
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b634 BAND 1242x512 probe %u uv 0x%08x "
                "prog ca_uber_fragment_lp0_cp0_fo1 op 0x%08x 0x%08x -- one "
                "texel of the CLIENT'S surface (CPU read); predict texel "
                "(%u,%u) -> 0x%08x"
                % (probe, uv[0], OP1, OP2, tx, ty, pred))
        if wit and self.witness and self.build != "b688":
            # the predecessor's capture carries its own witness, not a b688
            # UVDMARK line -- that is what makes it a wrong image
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b687 UVDISTINCT band 1242x512 "
                "prog ca_uber_fragment_lp0_cp0_fo1 op 0x00000000 0x20244004 "
                "surf 0x95a6c000 probe 1 texel 100,600 uv 0x3f19999a "
                "0x3f333333 pred 0x40404040 scan 1 distinct 0")
        elif wit and self.witness:
            wop = wop if wop else (OP1, OP2)
            wprog = wprog if wprog else "ca_uber_fragment_lp0_cp0_fo1"
            wsurf = wsurf if wsurf is not None else surf
            wprobe = wprobe if wprobe is not None else probe
            self.lines.append(
                "OP2 GPU8916 F4b-2b: b688 UVDMARK band %s "
                "prog %s op 0x%08x 0x%08x surf %s probe %u "
                "texel %u,%u uv 0x%08x 0x%08x pred 0x%08x scan %u "
                "distinct %u"
                % (size, wprog, wop[0], wop[1], wsurf, wprobe,
                   tx, ty, uv[0], uv[1], pred, scan, distinct))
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
            distinct = len([t for t in top[:4] if t[1] > 0])
            seen = sum(t[1] for t in top)
            fmt = ("OP2 GPU8916 F4b: surface histogram: %u distinct in %u "
                   "changed -- " + " ".join(["0x%08x x%u"] * 4) +
                   " other %u seq %u box %u tgt %s mark 0")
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
        if self.build == "b688":
            if self.ident_line:
                out.append(
                    "OP2 GPU8916 F4b-2b: b688 UVDMARK -- the band runs "
                    "fo1 (kIr3SamTex, UV = c0.xy) with the CLIENT'S SURFACE "
                    "as mip[0]; the driver writes a distinct marker dword at "
                    "a texel in probe 2's and probe 3's third; predict each "
                    "probe's own CPU-read dword")
        elif self.build == "b687":
            out.append(
                "OP2 GPU8916 F4b-2b: b687 UVDISTINCT -- the band runs "
                "fo1 (kIr3SamTex, UV = c0.xy) with the CLIENT'S SURFACE "
                "as mip[0]; probes 1/2 prefer a texel whose dword differs "
                "from probe 0's; predict each probe's own CPU-read dword")
        else:
            out.append("OP2 GPU8916 F4b-2d: b685 FRAGCOORD R1X+IJ band "
                       "1242x512 hlsq1 0x02040100 XY 4->r1.x ZW 2->r0.z "
                       "clip 0x018b1000 hlsq3 0x3f3f3f04")
        out += self.lines
        if self.captured:
            out.append("=== captured 1048576 bytes ===")
        return "\n".join(out) + "\n"


def full(cycles=1, bbox=True, tops=None, **kw):
    log = Log()
    log.bbox = bbox
    for c in range(cycles):
        log.control()
        log.band(tops[c] if tops else None, **kw)
    return log


FIXTURES = {}
ALLOW_DUP = {
    "wrongprog": "same refusal: the program name is not fo1",
    "nosurf": "same refusal: the witness names no surface",
    "badprobe": "same refusal: the probe index is out of range",
    "mismatch": "same refusal: the witness surface is not the draw target",
    "markerswap": "same refusal: a distinct probe names a marker its probe does not own",
    "pagec": "same finding, the other measured value (page C)",
    "b687image": "same refusal: the previous build judged by this script",
    "nocapture": "same refusal: cut short instead of empty",
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the answers b688 can give -------------------------------------------

P0 = PRED            # probe 1's texel: the surface's own uniform dword
P1 = MARK1           # probe 2's marker texel
P2 = MARK2           # probe 3's marker texel


def triple(boxes, preds=(P0, P1, P2), distincts=(0, 1, 1), **kw):
    """Three band draws, probes 1..3, each with its own pred and box."""
    log = Log()
    for i in range(3):
        log.control()
        log.band(top=[(boxes[i], 4096) + FULL], probe=i + 1,
                 pred=preds[i], distinct=distincts[i], tx=100 + i, ty=600 + i,
                 **kw)
    return log


@fixture("honoured", "uv_honoured")
def _():
    # THE PREDICTION if the UV selects the texel: three distinct probes,
    # three distinct predictions (probe 1's surface dword and the two
    # markers), each box equals its own probe's dword.
    return triple((P0, P1, P2))


@fixture("ignored", "uv_ignored")
def _():
    # Distinct predictions, but every box is the SAME dword (probe 1's):
    # the UV named different texels and the sampler returned one.
    return triple((P0, P0, P0))


@fixture("wrong", "uv_wrong")
def _():
    # Distinct predictions, every box wrong, and not all the same dword.
    return triple((0x11111111, 0x22222222, 0x33333333))


@fixture("partial", "partial_uv_partial")
def _():
    # Probe 1 matches, probes 2/3 do not and differ from each other.
    return triple((P0, 0x22222222, 0x33333333))


@fixture("notdisc", "uv_not_discriminated")
def _():
    # No marker found: probes 2/3 fall back to probe 1's dword, distinct 0
    # everywhere. REFUSE: the UV is untested.
    return triple((P0, P0, P0), preds=(P0, P0, P0), distincts=(0, 0, 0))


@fixture("badmarker", "invalid_marker_missing")
def _():
    # Probe 2 says distinct 1 but its prediction is not the marker the
    # driver writes for probe 2: the surface was not made non-uniform by
    # the b688 path.
    return triple((P0, P1, P2), preds=(P0, 0x40203004, P2))


@fixture("markerswap", "invalid_marker_missing")
def _():
    # Distinct 1 with a marker dword, but the WRONG probe's marker.
    return triple((P0, P1, P2), preds=(P0, MARK2, MARK1))


@fixture("pagec", "uv_wrong")
def _():
    # The box is page C (0xff80xxxx): the descriptor did not move to the
    # surface. Shares uv_wrong on purpose -- the finding is "not the
    # surface", and the message names page C.
    return full(probe=2, pred=MARK1, distinct=1,
                tops=[[(PAGEC, 4096) + FULL]])


@fixture("degenerate", "surf_degenerate")
def _():
    # No non-zero texel found below row 512: scan 0 and a zero prediction.
    return full(scan=0, pred=0x00000000, distinct=0,
                tops=[[(0x00000000, 4096) + FULL]])


@fixture("mixed", "partial_surf_mixed")
def _():
    # A constant UV samples one texel, so a box with two distinct dwords is
    # a different observation.
    return full(tops=[[(PRED, 4000) + FULL, (PAGEC, 96, 0, 3, 0, 63)]])


@fixture("short", "partial_surf_box")
def _():
    # The b587 line says the box retired full (geometry is the closed stage)
    # but the histogram saw fewer than 4096 changed dwords.
    return full(tops=[[(PRED, 4000) + FULL]], changed=4096)


# ---- the witness: the precondition of the whole boot ---------------------

@fixture("nowitness", "invalid_no_sampler_witness")
def _():
    # The identity line is in the log but no per-draw witness line is: a box
    # that equals the prediction must not be read as a fetch.
    return full(wit=False)


@fixture("wrongop", "invalid_sampler_not_carried")
def _():
    # The witness reports instruction words that are not kIr3SamTex.
    return full(wop=(0x00000000, 0x20244005))


@fixture("wrongprog", "invalid_sampler_not_carried")
def _():
    # The witness names a program other than fo1.
    return full(wprog="ca_uber_fragment_lp0_cp0_fo6")


@fixture("nosurf", "invalid_subject_mismatch")
def _():
    # The witness names no surface (0x00000000): the descriptor's subject is
    # not the client's surface.
    return full(wsurf="0x00000000")


@fixture("badprobe", "invalid_subject_mismatch")
def _():
    # The probe index is not in 1..3.
    return full(wprobe=4)


@fixture("mismatch", "invalid_subject_mismatch")
def _():
    # The witness names a surface that is not the draw's target.
    return full(wsurf=OTHER_PHYS)


@fixture("noident", "invalid_wrong_image")
def _():
    # Neither the one-shot identity line nor a witness line: the capture
    # names no build and must be refused, never read.
    log = full(wit=False)
    log.ident_line = False
    return log


@fixture("b687image", "invalid_wrong_image")
def _():
    # The b687 image, judged by the b688 script: wrong question, wrong
    # tokens.
    log = Log(build="b687")
    log.control()
    log.band()
    return log


# ---- refusals: the measurement is not there -----------------------------

@fixture("shifted", "invalid_pairing")
def _():
    # A b587 line corrupted by the serial console: the band list loses an
    # entry and the tail alignment shifts the pairs. The band size of each
    # pair no longer matches the witness, and the pairing must refuse rather
    # than compare a witness with another draw's box.
    log = Log()
    for sz in ("1242x512", "1242x256", "1242x512", "1242x256"):
        log.control()
        log.band(size=sz)
    for i, ln in enumerate(log.lines):
        if "b587 M3 surface 2 box 64" in ln and "seq 104..106" in ln:
            log.lines[i] = (
                "OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys "
                "0x95a6c000 landed 4 changed 4096/4096 first 0x40404040 "
                "rows 0..63 cols 0..63 outside 1 us 23006 loSkR1BRwAiPeI T: "
                "padd 15242o2d6 ps=qx2163e.d85  rarg")
    return log


@fixture("nohist", "partial_no_histogram")
def _():
    return full(hist=False)


@fixture("nobbox", "invalid_no_bbox")
def _():
    return full(bbox=False)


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
    # landed 4 but changed 0/4096: geometry is the closed stage.
    log = Log()
    log.control()
    log.band(top=[(PRED, 0) + FULL], changed=0)
    return log


@fixture("empty", "gpu_no_capture")
def _():
    # A 0-byte log: nothing was read, so the verdict must refuse on the size,
    # never call it a wrong image (the b633 rule).
    return ""


@fixture("nocapture", "gpu_no_capture")
def _():
    log = full()
    log.captured = False
    return log


@fixture("nolog", "invalid_no_log")
def _():
    return None


def run(name):
    fn, expect = FIXTURES[name]
    path = os.path.join(OUT, "b688fx-%s-cycle.log" % name)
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
        [os.path.join(ROOT, "tools", "b688-verdict.sh"), "b688fx-%s" % name],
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
            path = os.path.join(OUT, "b688fx-%s-cycle.log" % name)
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
