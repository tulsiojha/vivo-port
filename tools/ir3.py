#!/usr/bin/env python3
"""ir3.py -- the ONE authoritative a3xx instruction encoder for this port.

WHY THIS FILE EXISTS (b678, Defect B).

b677's discriminator was specified from comments that were wrong: `kIr3ScanDEF`
claimed it read (r3, r1, r2) and the verdict's expected dwords were derived from
that claim, so the observed `0x90400000` matched neither prediction and the
regid question stayed open.  The comments, the C literals and the shell
expectations were three copies of the same assumption and nothing checked them
against each other.

There is now exactly one place where a register becomes bits: here.  The C++
file holds literals, this file holds the RULES, and `--check` refuses if the
literals are not the words these rules produce.  A shell script that needs an
expected dword asks for it here; it never re-derives one.

WHAT IS DERIVED AND WHAT IS MEASURED.

Derived (from `ref/mesa-22.3.6/ir3-common.xml`, and confirmed twice on
hardware):

  #reg-gpr   SWIZ = bits 0:1, GPR = bits 2:7      ->  regid = 4*reg + comp
  #reg-const SWIZ = bits 0:1, CONST = bits 2:10   (11-bit field)
  #multisrc-const adds the const marker at bits 11:13 = "x10" (bit 12)
  cat2 SRC1 = bits 0:15 of the low dword, SRC2 = bits 16:31
  cat1/cat2 DST = bits 32:39, i.e. the low byte of the high dword
  cat1 mov   OPC = bits 57:58 = 00, cat = bits 61:63 = 001
  cat2       cat = bits 61:63 = 010

  The `regid = 4*reg` form is ALSO measured: b392 (SP_FS_MRT[0].REGID 0 -> r0,
  4 -> r1).  Two independent sources, which is the standard this project asks
  of a fact before it is used to build an expectation.

Measured, NOT derived -- and this matters:

  MUL_CTRL = 0x40C00000 is the control word of the instruction this port has
  been calling `mul.f32 rD.c, rS.c, c4.c`.  The a6xx XML says `mul.f` is bits
  53:58 = 000011; the measured word has 000110 there, which the same XML calls
  `absneg.f` -- a ONE-SOURCE opcode that cannot carry the SRC2 these words all
  carry.  The field therefore sits at 54:59 on this hardware (one bit higher
  than the a6xx layout) or a3xx numbers its cat2 opcodes differently.  Both
  readings give the same instruction here and the same practical rule:

      THE OPCODE IS A TEMPLATE.  NEVER DECODE ONE FROM THE a6xx XML.

  Nothing in b678 depends on which ALU op it is: the discriminator sends the
  candidate and the reference through the IDENTICAL word, so the test survives
  any monotone opcode.  See kIr3Disc's comment.

MOV_CTRL = 0x20444000 is `mov.f32f32 rD.c, <32-bit immediate>`; it is measured
end to end -- `mov r0.w, 1.00` (0x3f800000) produced A = 0xff in b621 and
`mov r0.w, 0.25` (0x3e800000) produced A = 0x40 in b673/b674.

Usage:
    tools/ir3.py regid 4            -> 16
    tools/ir3.py decode 0x10100010 0x40C00000
    tools/ir3.py mul 0 0 4 0        -> 0x10100010 0x40C00000
    tools/ir3.py mov 0 3 0.25       -> 0x3e800000 0x20444003
    tools/ir3.py progs              -> the b678 program table, as literals
    tools/ir3.py check              -> exit 1 unless the .cpp holds these words
"""

import struct
import sys

# ---- fields (derived) ------------------------------------------------------

MUL_CTRL = 0x40C00000          # measured template, see the header
MOV_CTRL = 0x20444000          # measured template
END = (0x00000000, 0x03000000)  # measured; the terminator every program uses

CONST_MARKER = 0x1000          # #multisrc-const: bits 11:13 = "x10"


def regid(reg, comp=0):
    """The `#reg-gpr` / `#reg-const` packing: 4*reg + comp."""
    if not 0 <= reg <= 63:
        raise ValueError("register %r out of range" % (reg,))
    if not 0 <= comp <= 3:
        raise ValueError("component %r out of range" % (comp,))
    return (reg << 2) | comp


def src1(reg, comp=0):
    """cat2 SRC1 as it sits in bits 0:7 of the low dword."""
    return regid(reg, comp)


def src2_const(idx, comp=0):
    """cat2 SRC2 naming a constant, as it sits in bits 16:31 of the low dword."""
    return CONST_MARKER | ((idx << 2) | comp)


def mul(dst_reg, dst_comp, s1_reg, s1_comp, cidx, ccomp):
    """`mul.f32 rD.c, rS.c, cN.c` -- two register fields moved, template fixed."""
    lo = src1(s1_reg, s1_comp) | (src2_const(cidx, ccomp) << 16)
    hi = MUL_CTRL | regid(dst_reg, dst_comp)
    return lo, hi


def mov_imm(dst_reg, dst_comp, value):
    """`mov.f32f32 rD.c, <immediate>` -- the immediate is the whole low dword."""
    lo = struct.unpack("<I", struct.pack("<f", value))[0]
    hi = MOV_CTRL | regid(dst_reg, dst_comp)
    return lo, hi


# ---- decoder (only for the fields above; the opcode is printed as a template)

def decode(lo, hi):
    """Name the fields of one 64-bit instruction, without naming the opcode.

    cat1 and cat2 do NOT share a source layout: cat2 puts SRC1 in bits 0:15 and
    SRC2 in 16:31, while cat1 puts a GPR in 0:7, a constant index in 0:10 or a
    whole 32-bit immediate in 0:31.  Decoding a cat1 word with the cat2 rule
    invents a second source that is not there, so the two are printed apart.
    """
    cat = (hi >> 29) & 0x7
    dst = hi & 0xFF
    out = ["cat%d" % cat, "dst r%d.%s" % (dst >> 2, "xyzw"[dst & 3])]
    if cat == 1:
        # a GPR source and a small constant index are the same bits; only the
        # immediate form is unambiguous, so print the raw field and say so.
        out.append("src 0x%08x (gpr 0:7 / const 0:10 / immed 0:31)" % lo)
        return " ".join(out)
    s1 = lo & 0xFF
    s2 = (lo >> 16) & 0xFFFF
    out.append("src1 r%d.%s" % (s1 >> 2, "xyzw"[s1 & 3]))
    if s2 & CONST_MARKER:
        out.append("src2 c%d.%s" % (((s2 & 0x7FF) >> 2), "xyzw"[s2 & 3]))
    else:
        out.append("src2 r%d.%s" % ((s2 & 0xFF) >> 2, "xyzw"[s2 & 3]))
    return " ".join(out)


def regs_of(lo):
    """The GPR a cat2 SRC1 field names. The number a log line should print."""
    return (lo & 0xFF) >> 2, (lo & 0xFF) & 3


# ---- the b678 program table ------------------------------------------------
#
# ONE table, and the C++ literals are checked against it.  `marker` is the A
# byte the program writes: it is the ONLY thing that identifies which program a
# measured dword came from, so two entries must never share one.
#
# `reads` is (B, G, R) as (register, component) pairs, and it is not decoration:
# the band's own log line prints the registers DECODED FROM THE LITERALS, so a
# comment cannot disagree with the submission again.

PROGS = [
    # fo6's alpha immediate is 0.25 EXACTLY, not 0x40/255 (0.250980).  0.25*255
    # is 63.75 and quantises to 0x40, so the marker is right and the immediate
    # is not the pattern the later programs use.  The first run of `check`
    # caught this -- the table said 0x3e808081 and the driver holds 0x3e800000.
    # fo6 is left byte-for-byte as b674 wrote it, because its captures are the
    # record; the table carries the literal instead of the formula.
    dict(name="fo6",  index=6,  marker=0x40, reads=[(1, 0), (2, 0), (3, 0)],
         alpha_imm=0.25,
         # fo2 (kIr3MovQuarter) writes 0.25 into ALL FOUR channels, i.e.
         # 0x40404040 -- which forges fo6's alpha byte.  The A byte alone
         # therefore does not identify fo6, and the b678 capture proved it:
         # the client quad ran fo2 and its histogram was marked `mark 1`.
         # The pair (A == 0x40, dword != 0x40404040) does identify it.  This is
         # the same exclusion b675's harness had to apply to the fo6 family;
         # it is a property of the marker, so it lives here and not in a
         # verdict that would have to remember it.
         exclude=[0x40404040],
         why="the reference scan: r1,r2,r3 straight to B,G,R at c4.x"),
    dict(name="fo7",  index=7,  marker=0x60, reads=[(4, 0), (5, 0), (6, 0)],
         why="scan r4,r5,r6"),
    dict(name="fo8",  index=8,  marker=0x70, reads=[(7, 0), (8, 0), (9, 0)],
         why="scan r7,r8,r9"),
    dict(name="fo11", index=11, marker=0xA0, reads=[(1, 0), (3, 0), (1, 0)],
         why="THE DISCRIMINATOR: candidate r1 into B and R, reference r3 into G"),
]

CONST_IDX = 4      # the physical constant the band's shader reads as "c0"

# The order the band cycles them in, and which one carries the verdict.
CYCLE = ["fo6", "fo7", "fo8", "fo11"]
DISC = "fo11"


def program(p):
    """The ten dwords of one program, from its `reads` triple."""
    b, g, r = p["reads"]
    out = []
    out += list(mul(0, 0, b[0], b[1], CONST_IDX, 0))
    out += list(mul(0, 1, g[0], g[1], CONST_IDX, 0))
    out += list(mul(0, 2, r[0], r[1], CONST_IDX, 0))
    out += list(mov_imm(0, 3, p.get("alpha_imm", p["marker"] / 255.0)))
    out += list(END)
    return out


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    cmd = argv[1]
    if cmd == "regid":
        print(regid(int(argv[2], 0), int(argv[3], 0) if len(argv) > 3 else 0))
        return 0
    if cmd == "decode":
        lo, hi = int(argv[2], 0), int(argv[3], 0)
        print(decode(lo, hi))
        return 0
    if cmd == "mul":
        a = [int(x, 0) for x in argv[2:]]
        while len(a) < 6:
            a.append(CONST_IDX if len(a) == 4 else 0)
        lo, hi = mul(*a[:6])
        print("0x%08x 0x%08x" % (lo, hi))
        return 0
    if cmd == "mov":
        lo, hi = mov_imm(int(argv[2], 0), int(argv[3], 0), float(argv[4]))
        print("0x%08x 0x%08x" % (lo, hi))
        return 0
    if cmd == "progs":
        for p in PROGS:
            print("/* %s: marker 0x%02x, B<-r%d G<-r%d R<-r%d */" % (
                p["name"], p["marker"], p["reads"][0][0], p["reads"][1][0],
                p["reads"][2][0]))
            w = program(p)
            for i in range(0, 10, 2):
                print("\t0x%08xU, 0x%08xU," % (w[i], w[i + 1]))
        return 0
    if cmd == "markers":
        for p in PROGS:
            print("%s 0x%02x" % (p["name"], p["marker"]))
        return 0
    if cmd == "reads":
        # name marker B G R -- the registers each program must be decoded to
        for p in PROGS:
            b, g, r = p["reads"]
            print("%s 0x%02x %d %d %d" % (p["name"], p["marker"],
                                          b[0], g[0], r[0]))
        return 0
    if cmd == "subjects":
        # name marker excl[,excl]  -- what the verdict may treat as a subject
        for p in PROGS:
            ex = ",".join("0x%08x" % x for x in p.get("exclude", []))
            print("%s 0x%02x %s" % (p["name"], p["marker"], ex or "-"))
        return 0
    if cmd == "cycle":
        print(" ".join(CYCLE))
        return 0
    if cmd == "disc":
        print(DISC)
        return 0
    if cmd == "check":
        return check(argv[2] if len(argv) > 2 else
                     "xnu/iokit/Kernel/arm/OP2GPU8916.cpp")
    print("unknown command %r" % cmd)
    return 2


def check(path):
    """The literals in the driver must be the words these rules produce."""
    try:
        src = open(path).read()
    except OSError as exc:
        print("!! cannot read %s: %s" % (path, exc))
        return 2
    bad = 0
    for p in PROGS:
        want = program(p)
        # the array name the driver uses for this program
        name = {"fo6": "kIr3RegScanA", "fo7": "kIr3Scan456",
                "fo8": "kIr3Scan789", "fo11": "kIr3Disc"}[p["name"]]
        at = src.find("static const uint32_t %s[" % name)
        if at < 0:
            print("!! %-12s MISSING -- no `static const uint32_t %s[`" %
                  (p["name"], name))
            bad += 1
            continue
        body = src[at:src.find("};", at)]
        got = []
        for tok in body.replace(",", " ").split():
            if tok.startswith("0x") and tok.endswith("U"):
                got.append(int(tok[:-1], 16))
        if got != want:
            print("!! %-12s MISMATCH" % p["name"])
            for i in range(max(len(got), len(want))):
                g = got[i] if i < len(got) else None
                w = want[i] if i < len(want) else None
                if g != w:
                    print("     dword %2d: source %s  rules %s" % (
                        i, "0x%08x" % g if g is not None else "-",
                        "0x%08x" % w if w is not None else "-"))
            bad += 1
            continue
        print("ok %-12s %-14s 10 dwords match the rules" % (p["name"], name))
    # markers must be unique: attribution is by marker byte
    seen = {}
    for p in PROGS:
        if p["marker"] in seen:
            print("!! marker 0x%02x used by both %s and %s" %
                  (p["marker"], seen[p["marker"]], p["name"]))
            bad += 1
        seen[p["marker"]] = p["name"]
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
