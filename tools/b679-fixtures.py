#!/usr/bin/env python3
"""b679-fixtures.py -- prove the b679 harness before spending a boot on it.

    tools/b679-fixtures.py            build the fixtures, run the verdict, report
    tools/b679-fixtures.py --keep     leave out/b679fx-* on disk

WHY THIS EXISTS. The harness that reads a capture is code, and in this series it
has been wrong six times: b676 run 1 attributed a histogram to the wrong
program, b673 and b674 each read another program's dword, b677's expected values
came from a comment that was itself wrong, b678's own fixture set caught its own
control line, and b679's caught a rail guard that made three other guards
unreachable.

WHAT THE b679 BOOT TAUGHT IT, AFTER THE BOOT. Three defects that no fixture had
covered, and each of them is now a fixture of its own:

  * THE MODAL DWORD IS NOT THE MEASUREMENT. The old verdict read one dword per
    draw. b679's control box is `4 distinct -- 0xa0000000 x3923 0xa0ff0000
    x163`: the modal value says every channel is zero, and 163 fragments in the
    same box have B = 0x00 and R = 0xff. Reading the modal value called a
    perfectly good reference "blind". `railonly` is that capture, verbatim.

  * THE JOIN DID NOT CHECK THE TARGET. A band draw and its histogram were paired
    on a sequence number alone; b679's capture holds histograms for 0x95a6c000
    AND 0x978f6000 in one boot, plus histograms for control draws. `wrongtarget`
    makes a histogram with the right sequence number and the wrong address.

  * A MISSING HISTOGRAM WAS READ AS A ZERO DWORD. An empty join produced
    `set --` with no arguments and `$(( ))` read it as 0, i.e. as the dword
    0x00000000 -- the one value that must never be invented. `nojoint` is a
    discriminator with no candidate at all.

THE LOG IS BUILT FROM THE ENCODER, NOT FROM MEMORY. The `src` words and the
`cat` triple in every synthetic band line come from tools/ir3.py's own program
table, so a fixture cannot assert a word the driver would never emit.

Each fixture is written as out/b679fx-<name>-cycle.log and read by
tools/b679-verdict.sh <name>, i.e. through the same entry point a real capture
uses. Nothing here reaches into the verdict's internals.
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
IDENT = {"b678": ir3.build("b678")["ident"], "b679": ir3.build("b679")["ident"]}
CYCLE = {"b678": ir3.build("b678")["cycle"], "b679": ir3.build("b679")["cycle"]}

PHYS = "0x95a6c000"
OTHER_PHYS = "0x978f6000"


def dword(prog, b=0x00, g=0x00, r=0x80):
    return ((MARK[prog] << 24) | ((r & 0xFF) << 16) |
            ((g & 0xFF) << 8) | (b & 0xFF))


# THE BASELINE IS THE b679 CAPTURE, NOT A HOPED-FOR WORLD. Every box below is
# the box that boot actually measured. fo12's is `0xb000ff00 x149 0xb0000000
# x3947`; fo11's and fo6's are `...0000 x3923 ...ff0000 x163`. A baseline that
# is the real capture means the suite's first answer is the answer the machine
# gave, and every other fixture is a named departure from it.
BASE = {
    "fo12": [(0xB000FF00, 149), (0xB0000000, 3947)],
    "fo11": [(0xA0000000, 3923), (0xA0FF0000, 163)],
    "fo6":  [(0x40000000, 3923), (0x40FF0000, 163)],
    "fo7":  [(dword("fo7", b=0x00, g=0x00, r=0x40), 4096)],
    "fo8":  [(dword("fo8", b=0x00, g=0x00, r=0x40), 4096)],
}


class Log:
    """Builds a capture the way the driver would print it."""

    def __init__(self, build="b679"):
        self.build = build
        self.lines = []
        self.seq = 100          # drawInto()'s counter; 2 per band draw
        self.captured = True
        self.ident = IDENT[build]
        self.style = build
        self.cycle = CYCLE[build]

    def band(self, prog, top, landed=4, hist=True, enc=None, hist_seq=None,
             band_line=True, cat=None, style=None, refused=False, phys=None,
             hist_phys=None, distinct=None, hist_box=64):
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
            style = style or self.style
            if style == "b678":
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b674 BAND 1242x512 prog "
                    "ca_uber_fragment_lp0_cp0_%s src1 0x%08x 0x%08x 0x%08x "
                    "-> B r%d.x G r%d.x R r%d.x -- no texel is predicted; the "
                    "registers are decoded from the words above, not from a "
                    "comment" % (prog, w[0], w[2], w[4], rb, rg, rr))
            elif cat == "none":
                self.lines.append(
                    "OP2 GPU8916 F4b-2b: b674 BAND 1242x512 prog "
                    "ca_uber_fragment_lp0_cp0_%s src 0x%08x 0x%08x 0x%08x "
                    "-> B r%d.x G r%d.x R r%d.x -- no texel predicted; fields "
                    "decoded from the words"
                    % (prog, w[0], w[2], w[4], rb, rg, rr))
            else:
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
            % (phys, landed, sum(c for _, c in top) if landed == 4 else 0,
               first, s0, s1, prog))
        if hist:
            hs = s0 + 1 if hist_seq is None else hist_seq
            slots = list(top[:4])
            other = sum(c for _, c in top[4:])
            while len(slots) < 4:
                slots.append((0x00000000, 0))
            if distinct is None:
                distinct = len([t for t in top if t[1] > 0])
            seen = sum(c for _, c in top)
            fmt = ("OP2 GPU8916 F4b: surface histogram: %u distinct in %u "
                   "changed dwords -- " + " ".join(["0x%08x x%u"] * 4) +
                   " other %u r0 0x%08x 0x%08x 0x%08x rm 0x%08x 0x%08x "
                   "0x%08x seq %u box %u stride 1280 tgt %s mark 1")
            self.lines.append(
                fmt % ((distinct, seen) +
                       tuple(v for slot in slots for v in slot) +
                       (other, slots[0][0], slots[0][0], slots[0][0],
                        slots[0][0], slots[0][0], slots[0][0], hs,
                        hist_box, hist_phys or phys)))
        return self

    def control(self, landed=4):
        if landed == 4:
            self.lines.append(
                "OP2 GPU8916 F4b: control: fences 4/4 rbbm 0x80004001 busy "
                "HI,CP_NRT,GPU rptr 14713 wptr 14713")
            self.lines.append(
                "OP2 GPU8916 F4b: control: tail wait=1 zpass=1 flush=1 have "
                "0x5000056c 0x5000056d 0x5000056b want 0x5000056c 0x5000056d "
                "0x5000056b -- retired -- all three tail packets returned")
        else:
            self.lines.append(
                "OP2 GPU8916 F4b: control: fences %u/4, want 0..0, have "
                "0x00000000 0x00000000 0x00000000 0x00000000 (prefill "
                "0xcdcdcdcd) RPTR=14713 WPTR=14790 start=0 w=96 "
                "fault=0x00000000 int0=0x00000000 me=0x00000000" % landed)
        return self

    def text(self):
        out = []
        if self.ident:
            out.append(self.ident)
        out += self.lines
        if self.captured:
            out.append("=== captured 1048576 bytes ===")
        return "\n".join(out) + "\n"


def full(**over):
    """Every program in the cycle measured, in the real b679 world."""
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, over.get(p, BASE[p]))
    return log


FIXTURES = {}
# name -> why sharing a token is the point. Two kinds:
#   "does not fire"  the fixture proves a fault is NOT triggered
#   "same fault"     a second, independent route to the same diagnosis
ALLOW_DUP = {
    "forge": "does not fire",
    "oneunpaired": "does not fire",
    "wrongtarget": "same fault",
    "wrongbox": "same fault",
}


def fixture(name, expect):
    def deco(fn):
        FIXTURES[name] = (fn, expect)
        return fn
    return deco


# ---- the two conclusions about the cat1 path ------------------------------
#
# `honoured` is SYNTHETIC IN ONE RESPECT AND MUST STAY LABELLED AS SUCH: a
# pairing off both rails is what a PASS needs, and a bit copy of an
# integer-valued register cannot produce one. The branch has to be shown
# reachable, so the fixture supplies a value the machine cannot; `railonly`,
# below, is the same world with the answer the machine actually gave.

@fixture("honoured", "pass_cat1_regid_honoured")
def _():
    return full(fo12=[(0xB040FF40, 4096)])      # B == R == 0x40, G == 0xff


@fixture("ignored", "negative_cat1_regid_ignored")
def _():
    # B = 0x00, R = 0xff, both naming r1 -> the field is ignored.
    return full(fo12=[(0xB00000FF, 4096)])


@fixture("oneunpaired", "negative_cat1_regid_ignored")
def _():
    # 4095 fragments agree and ONE disagrees. An honoured field forces B == R
    # in every fragment, so one is enough -- and 4095 agreeing cannot undo it.
    return full(fo12=[(0xB0000000, 4095), (0xB00000FF, 1)])


# ---- the rails: the b679 answer ------------------------------------------

@fixture("railonly", "invalid_cat1_zero_rail")
def _():
    # THE REAL b679 CAPTURE, box for box. The discriminator's whole box pairs
    # B == R at 0x00, so the equality cannot separate 'one register read twice'
    # from 'two slots that both read ~0'.
    return full()


@fixture("satpair", "invalid_cat1_saturated_pair")
def _():
    return full(fo12=[(0xB0FF00FF, 4096)])      # every dword pairs at 0xff


@fixture("bothrails", "invalid_cat1_rail")
def _():
    return full(fo12=[(0xB000FF00, 2048), (0xB0FF00FF, 2048)])


@fixture("allsaturated", "invalid_cat1_saturated_all")
def _():
    return full(fo12=[(0xB0FFFFFF, 4096)])


@fixture("degenerate", "invalid_cat1_degenerate")
def _():
    return full(fo12=[(0xB0000000, 4096)])


# ---- the cat2 control, read as a box -------------------------------------

@fixture("controlchanged", "invalid_control_changed")
def _():
    # The control now pairs OFF both rails, i.e. it behaves as if its field
    # were honoured -- but b678 measured B != R for it in two boots.
    return full(fo11=[(0xA0800080, 4096)])


@fixture("controlblind", "invalid_control_blind")
def _():
    # ONE dword for the whole box and every channel zero: the control cannot
    # separate the slots at all. This is the case the old modal read confused
    # with `railonly`, and the reason the box has to be read in full.
    return full(fo11=[(0xA0000000, 4096)])


@fixture("controlrail", "invalid_control_rail")
def _():
    # The control varies, but every dword is paired at a rail, so it separates
    # nothing.
    return full(fo11=[(0xA000FF00, 2048), (0xA0FF00FF, 2048)])


# ---- the join, which was not a join --------------------------------------

@fixture("wrongtarget", "invalid_misattributed")
def _():
    # fo12's histogram exists at the right sequence number but reports a
    # different target address -- b679's capture really does hold histograms
    # for two targets in one boot. A candidate that disagrees on the target is
    # not a candidate, so the draw has no measurement and the box that does
    # exist is a subject belonging to no band submission. Same diagnosis as
    # `misattributed` by a second route: that fixture invents an unrelated
    # sequence number, this one uses a real draw and a wrong address.
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist_phys=OTHER_PHYS if p == "fo12" else None)
    return log


@fixture("wrongbox", "partial_missing_program")
def _():
    # fo12's histogram exists at the right sequence number and the right target
    # but reports a 128-dword window instead of the 64 the band drew into. The
    # join demands all three, so this is not a candidate and the discriminator
    # is left with nothing -- a measurement of a different window is not a
    # measurement of this one.
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist_box=128 if p == "fo12" else 64)
    return log


@fixture("nojoint", "partial_missing_program")
def _():
    # The discriminator has no histogram at all: not a zero dword, not a
    # constant -- a measurement that does not exist.
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=(p != "fo12"))
    return log


# ---- refusals: the test itself was wrong ---------------------------------

@fixture("dupmarker", "invalid_duplicate_marker")
def _():
    return full(fo6=[(dword("fo12"), 4096)])


@fixture("wrongvalue", "invalid_wrong_value")
def _():
    # fo12's box carries a dword whose A byte is 0xff, i.e. another program's.
    # EVERY dword is checked now, so a minority value cannot hide.
    return full(fo12=[(0xB000FF00, 4000), (0xFF800000, 96)])


@fixture("encoding", "invalid_register_encoding")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], enc=(9, 3, 1) if p == "fo12" else None)
    return log


@fixture("category", "invalid_category_encoding")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], cat=(2, 2, 2) if p == "fo12" else None)
    return log


@fixture("misattributed", "invalid_misattributed")
def _():
    log = full()
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed dwords "
        "-- 0xb0000000 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "r0 0xb0000000 0xb0000000 0xb0000000 rm 0xb0000000 0xb0000000 "
        "0xb0000000 seq 999 box 64 stride 1280 tgt 0x95a6c000 mark 1")
    return log


@fixture("forge", "pass_cat1_regid_honoured")
def _():
    # 0x40404040 is fo2's constant, which forges fo6's alpha byte. It is not a
    # subject, because fo6's exclusion list names it -- so a client quad writing
    # it must NOT read as a misattributed measurement. Same outcome as
    # `honoured` on purpose: what it proves is that the fault does NOT fire.
    log = full(fo12=[(0xB040FF40, 4096)])
    log.lines.append(
        "OP2 GPU8916 F4b: surface histogram: 1 distinct in 4096 changed dwords "
        "-- 0x40404040 x4096 0x00000000 x0 0x00000000 x0 0x00000000 x0 other 0 "
        "r0 0x40404040 0x40404040 0x40404040 rm 0x40404040 0x40404040 "
        "0x40404040 seq 263 box 64 stride 1280 tgt 0x95a51000 mark 1")
    return log


@fixture("wrongimage", "invalid_wrong_image")
def _():
    log = full()
    log.ident = ("OP2 GPU8916 F4b-2b: b677 SCAN r4-r12 + DISCRIM -- fo7/fo8/fo9 "
                 "scan r4-r6/r7-r9/r10-r12")
    return log


@fixture("refused", "gpu_band_refused")
def _():
    # b679's FIRST capture, as a fixture: the pipe hung before the band ran.
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], refused=(p == "fo6"))
    return log


# ---- refusals: the measurement is incomplete ------------------------------

@fixture("nohist", "partial_no_histogram")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], hist=False)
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


@fixture("nocat", "partial_no_category_evidence")
def _():
    log = Log()
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p], cat="none")
    return log


# ---- refusals: the GPU did not finish -------------------------------------

@fixture("noretire", "gpu_no_retire")
def _():
    log = Log()
    for p in log.cycle:
        log.control(landed=3)
        log.band(p, BASE[p], landed=3)
    return log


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
        log.band(p, [(0xB0000000, 0)])
    return log


@fixture("nolog", "invalid_no_log")
def _():
    return None


# ---- the previous build, judged by the same script ------------------------

@fixture("b678image", "negative_regid_ignored")
def _():
    # A b678-shaped capture: different identity, different cycle, no `cat`
    # field. The verdict must pick b678's table from the identity line and
    # reproduce b678's conclusion -- which is what makes this script a
    # generalisation of b678-verdict.sh rather than a divergent copy.
    log = Log(build="b678")
    for p in log.cycle:
        log.control()
        log.band(p, BASE[p])
    return log


def run(name):
    fn, expect = FIXTURES[name]
    path = os.path.join(OUT, "b679fx-%s-cycle.log" % name)
    log = fn()
    if log is None:
        if os.path.exists(path):
            os.remove(path)
    else:
        with open(path, "w") as fh:
            fh.write(log.text())
    res = subprocess.run(
        [os.path.join(ROOT, "tools", "b679-verdict.sh"), "b679fx-%s" % name],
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
            print("   !! NOT EXCLUSIVE -- %d verdict lines; a harness that can "
                  "say two things about one log is ambiguous" % len(tokens))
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
            path = os.path.join(OUT, "b679fx-%s-cycle.log" % name)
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
