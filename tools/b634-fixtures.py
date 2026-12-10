#!/usr/bin/env python3
"""
b634-fixtures.py -- one synthetic log per VERDICT the b634 runner can emit,
so `verdict-exclusive.sh --cover` can prove two properties at once:

  EXCLUSIVITY  every log yields exactly one `VERDICT:` line
  COVERAGE     every token is reachable, i.e. no branch is dead code

Why a generator and not hand-written files: b632's fixtures were built ad hoc
in /tmp and two of them silently did not change when the marker text was
edited, because an earlier replacement had already rewritten the string the
second one searched for. One generator with one template cannot do that.

Usage:
    tools/b634-fixtures.py OUTDIR        # writes OUTDIR/*.log, prints the list

WHAT IS DIFFERENT FROM b633's FIXTURES

b633's subject was page C, whose content this driver OWNS, so every expected
dword was a literal that could be simulated once. b634's subject is the
client's own frame, whose content is not ours: the prediction is a CPU read of
the pixel the TP must fetch, so it varies per boot and per draw.

Two consequences for the fixtures:

  * The good fixture's predictions are three arbitrary but DISTINCT dwords.
    That is the property the criterion actually needs -- see DEGENERATE below.
  * Cross-rep consistency of a probe's dword is NOT expected and is NOT
    checked. The client redraws its frame between reps, so the same probe may
    legitimately read a different dword on the next rep. b633 could require
    consistency because page C was written once at init; b634 cannot, and a
    runner that demanded it would report a fault on a correct boot.

DEGENERATE: if the frame is uniform where the probes land, every prediction is
the same dword and a WRONG address would also match. The test then has no
discriminating power, so `degenerate_subject` refuses instead of passing. That
is the same class as the b633 confound, one level up: a measurement whose value
equals another hypothesis's value has not measured anything.

THE SHAPE

Each rep is: b592 rep line, b590 before line, [SURF line once], layer A's BAND
line (1242x512), layer B's BAND line (1242x256, issued second, covering the top
256 rows), then eight row lines at 0,64,...,448. Rows below 256 therefore carry
layer B's probe and rows at or above 256 carry layer A's -- the geometric
pairing the runner's criterion is built on.
"""

import os
import sys

MARK = ("OP2 GPU8916 F4b-2b: b634 M6.2c SURFSUBJ -- the band's texture "
        "subject is the CLIENT'S own surface (1242x2208 at bpr 5120)")

# The client's declared geometry, as its create line reports it.
W, H, BPR = 1242, 2208, 5120

# probe -> (uv bits, texel x, texel y). These are the SURFACE probes
# (kOp2TexUVSurf): 0.40 / 0.62 / 0.85, all below the band's 512 rows.
PROBES = {
    1: ("0x3ecccccd", 496, 883),
    2: ("0x3f1eb852", 770, 1368),
    3: ("0x3f59999a", 1055, 1876),
}

# Three distinct dwords -- the good fixture's CPU-read predictions.
PRED = {1: "0xff203040", 2: "0xff405060", 3: "0xff607080"}

PROG_OK = "0x00000000 0x20244004"     # kIr3SamTex: mov r1.x, c0.x
PROG_VAR = "0x02c04040 0xc7c20000"    # kIr3FsVarCol: ldlv r0.xy, l[32]

# Page C's descriptor, which every non-band draw must keep.
PAGEC_C1 = "0x00100004"
PAGEC_C2 = "0x01400000"
# What the CLIENT's surface would encode -- the leak signature.
SURF_C1 = "0x%08x" % ((W << 14) | H)          # 0x013688a0
SURF_C2 = "0x%08x" % ((BPR & 0x3ffff) << 12)  # 0x01400000, same as page C


def surf_line(pred=PRED, nread=3, w=W, h=H, bpr=BPR, sid=2):
    """The CPU-read prediction line. `nread` is how many reads EXECUTED."""
    return ("OP2 GPU8916 F4b-2b: b634 SURF id %d 0x95f54000+0x0 %dx%d bpr %d "
            "seg 0x1000000 kaddr 0xffffffe000a00000 read %d/3 -- the subject "
            "is the CLIENT'S frame; predict by CPU read: "
            "(u 0.40 -> texel %d,%d) %s, (0.62 -> %d,%d) %s, "
            "(0.85 -> %d,%d) %s"
            % (sid, w, h, bpr, nread,
               PROBES[1][1], PROBES[1][2], pred[1],
               PROBES[2][1], PROBES[2][2], pred[2],
               PROBES[3][1], PROBES[3][2], pred[3]))


def band(h, probe, dword, prog=PROG_OK, subject="the CLIENT'S surface (CPU read)"):
    uv, tx, ty = PROBES[probe]
    return ("OP2 GPU8916 F4b-2b: b634 BAND 1242x%d probe %d uv %s "
            "prog ca_uber_fragment_lp0_cp0_fo1 op %s -- one texel of %s; "
            "predict texel (%d,%d) -> %s"
            % (h, probe, uv, prog, subject, tx, ty, dword))


def before(sid=2, w=W, h=H, bpr=BPR):
    return ("OP2 FB: b590 before: surface %d %dx%d bpr %d nz 2710336/2743296 "
            "content x 0..1241 y 0..2207" % (sid, w, h, bpr))


def row(r, dword):
    return ("OP2 FB: b590 row %d x 0..1241 ours 1242 zero 0 other 0 sent 0 "
            "left %s mid %s right %s" % (r, dword, dword, dword))


def nonband(const1=PAGEC_C1, const2=PAGEC_C2, after=False):
    if after:
        return ("OP2 GPU8916 F4b-2b: b634 NONBANDAFTER descriptor "
                "CONST1 %s CONST2 %s mip[0] 0x95f40000 -- the first non-band "
                "draw AFTER the band's own; it must still describe page C "
                "(CONST1 %s CONST2 %s), and a CONST1 of %s here would mean "
                "the band's descriptor reached the client's draws"
                % (const1, const2, PAGEC_C1, PAGEC_C2, SURF_C1))
    return ("OP2 GPU8916 F4b-2b: b634 NONBAND descriptor CONST1 %s CONST2 %s "
            "mip[0] 0x95f40000 -- a non-band draw must still describe page C "
            "(CONST1 %s CONST2 %s); if these match the band's line the "
            "per-arm separation did not hold"
            % (const1, const2, PAGEC_C1, PAGEC_C2))


def nosurf():
    return ("OP2 GPU8916 F4b-2b: b634 NOSURF id 2 -- no such surface; the "
            "band keeps page C and this boot says nothing about the client's "
            "frame")


def descpagec():
    return ("OP2 GPU8916 F4b-2b: b634 DESCPAGEC page C 0x95f40000 64x4 RGBA8 "
            "pitch 5120, PITCHALIGN 0; CONST0 0x4cc06880 CONST1 0x00100004 "
            "CONST2 0x01400000 INDX 14 -> mip[0] 0x95f40000. uv 0.15/0.55/0.85 "
            "-> texel (9,0)/(35,2)/(54,3). stride 5120 (PITCH) -> "
            "0xff800009/0xff800223/0xff800336; stride 256 (4xWIDTH) -> "
            "0xff800009/0xff8100a3/0xff8100f6; stride 64 -> "
            "0xff800009/0xff810043/0xff810066; stride 4096 (PITCHALIGN 8) -> "
            "0xff800009/0xff810823/0xff810c36")


def b623band(h, var=0):
    return ("OP2 GPU8916 F4b-2b: b623 band 1242x%d var %d -- the varying is "
            "written to the colour, so the criterion is the CONTENT: every "
            "dword must carry R 0x40, and empty is exactly 0xff400000" % (h, var))


def rep(n, pa, pb, pred=PRED, with_surf=True, rows=True, sid=2,
        w=W, h=H, bpr=BPR):
    """One rep: layer A (512 rows, probe pa) then layer B (256, probe pb)."""
    out = ["OP2 FB: b592 rep %d of 8 at vsync %d tick %d -- the same draw, "
           "repeated so a capture that starts late still sees one; the two "
           "counters are printed together so their ratio can be read instead "
           "of assumed" % (n, 1000 + n, 19000000 + n * 1800)]
    out.append(before(sid, w, h, bpr))
    if with_surf:
        out.append(surf_line(pred, sid=sid, w=w, h=h, bpr=bpr))
    out.append(band(512, pa, pred[pa]))
    out.append(b623band(512))
    out.append(band(256, pb, pred[pb]))
    out.append(b623band(256))
    if rows:
        # rows < 256 -> layer B (shorter, issued second); rows >= 256 -> A.
        for r in (0, 64, 128, 192):
            out.append(row(r, pred[pb]))
        for r in (256, 320, 384, 448):
            out.append(row(r, pred[pa]))
    return out


def log(*chunks):
    """A plausible boot preamble followed by the given lines."""
    head = [
        "OP2 GPU8916 F4b-2b: b634 M6.2c SURFSUBJ -- the band's texture "
        "subject is the CLIENT'S own surface (1242x2208 at bpr 5120), "
        "described from the surface's own geometry and predicted by a CPU "
        "read of the pixel the TP must fetch, with the count of reads that "
        "actually executed; the client's own draws keep page C, and a "
        "NONBANDAFTER line proves the per-arm separation on the far side of "
        "the band",
        "##### SESSION 1",
        descpagec(),
        nonband(),
        "OP2 GPU8916 F4b-2b: b584 C arm 120 off 0 c0z 0x00000078 -- the RED "
        "byte is the arm (tag 120 from arm); byte1 predicts 0x00",
    ]
    tail = [
        "OP2 GPU8916 F4b-2b: b600 control: all three tail packets returned",
        "OP2 GPU8916 F4b-2b: b600 control: fences 3/4, want 3/4",
        "OP2 GPU8916 F4b-2b: b600 control into the driver: page changed 0/4096",
    ]
    lines = []
    for c in chunks:
        if isinstance(c, list):
            lines.extend(c)
        else:
            lines.append(c)
    return "\n".join(head + lines + tail) + "\n"


def build():
    cases = {}

    # 1. nothing was read -- NOT a wrong image.
    cases["no_capture"] = ""

    # 2. an image with no b634 marker at all.
    cases["wrong_image"] = "\n".join([
        "##### SESSION 1",
        "OP2 GPU8916 F4b-2b: b633 M6.2b PITCHSEP -- page C is 64x4 at pitch "
        "5120 with PITCHALIGN 0",
        "OP2 FB: b592 rep 1 of 8 at vsync 1001 tick 19001800 -- x",
        "OP2 GPU8916 F4b-2b: b600 control: all three tail packets returned",
    ]) + "\n"

    # 3. a panic.
    cases["panicked"] = log("OP2 PANIC: msm8916 gpu timeout at 19001800",
                            rep(1, 1, 2))

    # 4. the varying is still declared: the pipe is wedged, so no colour is
    #    a reading of anything.
    wedged = rep(1, 1, 2)
    wedged[3] = b623band(512, var=1)
    cases["still_declaring"] = log(wedged)

    # 5. the band ran the varying reader, not the sampler.
    cases["wrong_program"] = log(rep(1, 1, 2, pred=PRED),
                                 band(512, 1, PRED[1], prog=PROG_VAR))

    # 6. the surface was unusable, so the subject stayed page C.
    cases["nosurf"] = log(nosurf(),
                          rep(1, 1, 2, with_surf=False))

    # 7. the CPU read was skipped for one probe: 0x00000000 would be
    #    ambiguous between black and never-got-there.
    cases["no_prediction"] = log(rep(1, 1, 2))
    cases["no_prediction"] = cases["no_prediction"].replace(
        "read 3/3", "read 2/3")

    # 8. the subject is some OTHER surface, not the client's frame.
    cases["wrong_geometry"] = log(rep(1, 1, 2, w=1242, h=512, bpr=4968))

    # 9. a probe landed inside the rows the band itself writes.
    inband = log(rep(1, 1, 2))
    inband = inband.replace("texel 496,883", "texel 186,331")
    cases["probe_in_band"] = inband

    # 10. the band never ran.
    cases["no_band"] = log(surf_line(), nonband())

    # 11. the band ran but no row carried a colour.
    cases["no_row"] = log(rep(1, 1, 2, rows=False))

    # 12. a band line names a subject this build does not have.
    cases["unknown_subject"] = log(rep(1, 1, 2),
                                   band(512, 1, PRED[1],
                                        subject="the SCANOUT buffer"))

    # 13. rows exist but cannot be paired with their own draw.
    unattr = rep(1, 1, 2)
    # Both submissions the same height: no shorter/taller split exists.
    unattr[3] = band(512, 1, PRED[1])
    unattr[5] = band(512, 2, PRED[2])
    cases["unattributable"] = log(unattr)

    # 14. the rows do not carry their own draw's prediction. Built so the
    #     OBSERVED SET is exactly the right three dwords -- which a set match
    #     would call a pass -- while every row is attributed to the wrong one.
    #     It carries a GOOD separation line on purpose: the separation is a
    #     precondition, and a fixture without it would be refused one branch
    #     earlier and would prove nothing about the attribution.
    mixed = rep(1, 1, 2)
    mixed[7] = row(0, PRED[1])      # row < 256 belongs to probe 2
    mixed[8] = row(64, PRED[3])
    mixed[9] = row(128, PRED[1])
    mixed[10] = row(192, PRED[2])   # this one is right, the rest are not
    cases["mixed"] = log(mixed, nonband(after=True))

    # 15. the frame is uniform where the probes land, so no address could be
    #     distinguished from any other.
    flat = {1: "0xff101010", 2: "0xff101010", 3: "0xff101010"}
    cases["degenerate_subject"] = log(rep(1, 1, 2, pred=flat))

    # 16. the band's descriptor reached the client's draws.
    leak = log(rep(1, 1, 2), nonband(after=True, const1=SURF_C1,
                                     const2=SURF_C2))
    cases["separation_failed"] = leak

    # 17. the SURF line and b590's own before line describe different
    #     surfaces -- two writers, one of them wrong.
    mism = log(rep(1, 1, 2))
    mism = mism.replace("surface 2 1242x2208 bpr 5120",
                        "surface 2 1242x512 bpr 4968")
    cases["subject_mismatch"] = mism

    # 18. the good one.
    cases["surf_sampled"] = log(rep(1, 1, 2), nonband(after=True))

    return cases


def main():
    outdir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/b634-fixtures"
    os.makedirs(outdir, exist_ok=True)
    cases = build()
    for name, text in cases.items():
        with open(os.path.join(outdir, name + ".log"), "w") as f:
            f.write(text)
    for name in cases:
        print(os.path.join(outdir, name + ".log"))


if __name__ == "__main__":
    main()
