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

MOV_IMM_CTRL = 0x20444000 is `mov.f32f32 rD.c, <32-bit immediate>`; it is
measured end to end -- `mov r0.w, 1.00` (0x3f800000) produced A = 0xff in b621
and `mov r0.w, 0.25` (0x3e800000) produced A = 0x40 in b673/b674.

b679 -- THE CAT1 SOURCE FORM IS BITS 53:54, AND THAT IS A DIFFERENT MECHANISM
FROM CAT2's.  cat2 carries its source as a 16-bit #multisrc whose bits 11:13
say GPR/const/immediate.  cat1 carries a whole 32-bit SRC field and selects its
FORM out of the high dword:

    ir3-cat1.xml  mov-gpr    pattern low=53 high=54  00
    ir3-cat1.xml  mov-const  pattern low=53 high=54  01
    ir3-cat1.xml  mov-immed  pattern low=53 high=54  10

Three separate bitsets, one field, three values -- so the GPR form is the
measured immediate word with exactly those two bits cleared:

    MOV_GPR_CTRL = MOV_IMM_CTRL & ~(0b11 << 21)   == 0x20044000

(bits 53:54 of the 64-bit word are bits 21:22 of the high dword.)  That is the
whole of the b679 change: the control word is ONE BIT PATTERN away from a word
whose execution this port has measured twice, and the source is an 8-bit
#reg-gpr -- the same #reg-gpr cat2 uses, which is what makes fo11 and fo12
comparable at all.

MOV_GPR_CTRL is NOT measured.  It is derived from the XML and from the
measured immediate word, and `verify-cat1` re-derives the field with an
independent bit extraction rather than by calling the encoder again.

Usage:
    tools/ir3.py regid 4            -> 16
    tools/ir3.py decode 0x10100010 0x40C00000
    tools/ir3.py mul 0 0 4 0        -> 0x10100010 0x40C00000
    tools/ir3.py mov 0 3 0.25       -> 0x3e800000 0x20444003
    tools/ir3.py movgpr 0 0 1 0     -> 0x00000004 0x20044000
    tools/ir3.py progs              -> the program table, as literals
    tools/ir3.py check              -> exit 1 unless the .cpp holds these words
    tools/ir3.py verify-cat1        -> independent check of the cat1 fields
    tools/ir3.py build  [tag]       -> the identity string the image prints
    tools/ir3.py cycle  [tag]       -> the programs the band cycles, in order
    tools/ir3.py disc   [tag]       -> the program that carries the verdict
    tools/ir3.py cat    <prog>      -> 1 or 2, the instruction category
"""

import re
import struct
import sys

# ---- fields (derived) ------------------------------------------------------

MUL_CTRL = 0x40C00000          # measured template, see the header
MOV_IMM_CTRL = 0x20444000      # measured template (cat1, source form 53:54=10)
# cat1 source FORM lives in bits 53:54 == hi bits 21:22; 00 is a GPR. Derived,
# not measured -- see the header.  The immediate word is the same instruction,
# so clearing those two bits changes the source form and nothing else.
MOV_GPR_CTRL = MOV_IMM_CTRL & ~(0x3 << 21)
# b700 -- the CONSTANT source form is 01 in the same bits (ir3-cat1.xml
# mov-const: pattern low=53 high=54 -> 01; kIr3CopyConst measures 0x20244000).
MOV_CONST_CTRL = (MOV_IMM_CTRL & ~(0x3 << 21)) | (0x1 << 21)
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
    hi = MOV_IMM_CTRL | regid(dst_reg, dst_comp)
    return lo, hi


def mov_gpr(dst_reg, dst_comp, s_reg, s_comp):
    """`mov.f32f32 rD.c, rS.c` -- cat1 with a GPR source.

    bits 8:31 of the low dword are zero (ir3-cat1.xml `mov-gpr` asserts
    `pattern low=8 high=31`), so the low dword IS the 8-bit #reg-gpr id.
    """
    lo = regid(s_reg, s_comp)
    hi = MOV_GPR_CTRL | regid(dst_reg, dst_comp)
    return lo, hi


def mov_const(dst_reg, dst_comp, cidx, ccomp):
    """`mov.f32f32 rD.c, cN.c` -- cat1 with a constant source (fo13/fo19).

    ir3-cat1.xml `mov-const`: bits 0:10 are the #reg-const (swiz 0:1, const
    2:10), bits 11:31 are zero, bits 53:54 are 01.  kIr3CopyConst's measured
    words 0x00000000 0x20244000 .. 0x00000003 0x20244003 are c0.{x,y,z,w}.
    """
    lo = regid(cidx, ccomp)
    hi = MOV_CONST_CTRL | regid(dst_reg, dst_comp)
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
#
# `cat` is the instruction category that performs the read: 2 for
# `mul.f32 rD.c, rS.c, cN.x` (measured, b674-b678) and 1 for
# `mov.f32f32 rD.c, rS.c` (derived, b679).  It is a property of the program, so
# it lives here and not in a verdict.

PROGS = [
    # fo6's alpha immediate is 0.25 EXACTLY, not 0x40/255 (0.250980).  0.25*255
    # is 63.75 and quantises to 0x40, so the marker is right and the immediate
    # is not the pattern the later programs use.  The first run of `check`
    # caught this -- the table said 0x3e808081 and the driver holds 0x3e800000.
    # fo6 is left byte-for-byte as b674 wrote it, because its captures are the
    # record; the table carries the literal instead of the formula.
    dict(name="fo6",  index=6,  marker=0x40, cat=2, reads=[(1, 0), (2, 0), (3, 0)],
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
         why="the reference scan: r1,r2,r3 straight to B,G,R at c1.x"),
    dict(name="fo7",  index=7,  marker=0x60, cat=2, reads=[(4, 0), (5, 0), (6, 0)],
         why="scan r4,r5,r6"),
    dict(name="fo8",  index=8,  marker=0x70, cat=2, reads=[(7, 0), (8, 0), (9, 0)],
         why="scan r7,r8,r9"),
    dict(name="fo11", index=11, marker=0xA0, cat=2, reads=[(1, 0), (3, 0), (1, 0)],
         why="b678 THE DISCRIMINATOR, cat2 mul: candidate r1 into B and R, "
             "reference r3 into G"),
    # b679 -- THE SAME THREE FIELDS, THE OTHER INSTRUCTION CATEGORY.  Nothing
    # else differs: same marker byte is NOT reused (0xb0, so a mixed-up page is
    # visible), same DST components, same f32/f32 types, same terminator.  The
    # only bytes that move are bits 53:54 of the three read instructions and
    # the 8-bit source field itself -- and the source field carries the SAME
    # #reg-gpr value cat2's SRC1 carried, which is what makes the two
    # programs' outputs comparable.
    dict(name="fo12", index=12, marker=0xB0, cat=1, reads=[(1, 0), (3, 0), (1, 0)],
         why="b679 THE CAT1 PROBE: fo11's fields through mov.f32f32 instead of "
             "mul.f32"),
    # b696 -- THE READ-ORDER PROBE.  fo11's three reads, same marker role,
    # different SLOT ORDER: the r1.x read that writes R goes first, the r3.x
    # read stays in the middle, and the r1.x read that writes B goes last.
    # `reads` stays (B, G, R) -- what each channel reads -- and `order` says
    # which channel each instruction slot writes.  `program()` builds the
    # words in slot order, so the literals in kIr3DiscOrder are these rules'
    # output and not a second copy of them.
    dict(name="fo14", index=14, marker=0xC0, cat=2, reads=[(1, 0), (3, 0), (1, 0)],
         order=[2, 1, 0],
         why="b696 THE READ-ORDER PROBE: fo11's two r1.x reads in swapped "
             "slots (R first, B last)"),
    # b697 -- THE CONSTANT-B PROBE.  fo6 with its B slot replaced by a cat1
    # `mov.f32f32 r0.x, <immediate>` (the instruction class fo2/kIr3MovQuarter
    # already uses for r0.x: 0x3e800000 0x20444000).  G and R stay fo6's
    # `mul r0.{y,z}, r{2,3}.x, c4.x`.  `reads` is (B, G, R): B has no register
    # source, so reads[0] is None and `const_b` carries the immediate.
    dict(name="fo15", index=15, marker=0xD0, cat=2,
         reads=[None, (2, 0), (3, 0)], const_b=0.5,
         why="b697 THE CONSTANT-B PROBE: fo6 with B <- mov.f32f32 r0.x, 0.5 "
             "(immediate) instead of mul r0.x, r1.x, c4.x"),
    # b697 -- THE COLOR-SWAP PROBE.  fo7's three reads (r4,r5,r6 -> B,G,R) with
    # its own marker; the draw's RB_MRT[0].BUF_INFO.COLOR_SWAP is 3 (XYZW)
    # instead of 0 (WZYX), so the shader's x component lands in byte 3 of the
    # dword instead of byte 0.  The swap is a property of the DRAW, not the
    # program, so `swap` is carried here for the witness expectation only.
    dict(name="fo16", index=16, marker=0xE0, cat=2, reads=[(4, 0), (5, 0), (6, 0)],
         swap=3,
         why="b697 THE COLOR-SWAP PROBE: fo7's instructions with the draw's "
             "RB_MRT[0].BUF_INFO.COLOR_SWAP=3 (XYZW) instead of 0 (WZYX)"),
    # b698 -- THE CONSTANT-B PROBE WITH AN UNIMPEACHABLE CONSTANT.  fo15's
    # shape (fo6's G and R reads, B from a cat1 immediate) with the immediate
    # 0.75 instead of 0.5: 0.75 quantises to 0xbf, which is neither of the two
    # states the FRAGCOORD input register has been measured in (0x40 = 311,
    # 0x80 = 621) and neither rail (0x00/0xff).  b697's fo15 read 0xd0404080
    # in a boot whose reference read 0x80, so the B byte alone could not say
    # whether the immediate or the register was written.  0xbf can.
    dict(name="fo17", index=17, marker=0xF0, cat=2,
         reads=[None, (2, 0), (3, 0)], const_b=0.75,
         why="b698 THE CONSTANT-B PROBE, DISTINCT CONSTANT: fo6 with "
             "B <- mov.f32f32 r0.x, 0.75 (0xbf) instead of mul r0.x, r1.x, c4.x"),
    # b699 -- THE CONSTANT-B PROBE WITH THE CONSTANT 0.6 (0x99).  b698's fo17
    # wrote 0.75 and its references read 0x404040bf / 0x604040bf: the input
    # register's B byte equalled the probe's own constant (0.75), exactly as
    # b697's 0.5 did.  The reference B byte has been 0x40 (b696), 0x80
    # (b697), 0xbf (b698).  fo18 writes 0.6 -> 0x99 (153/255 exactly), which
    # is none of those and neither rail; the boot says whether the reference
    # follows the constant (0x99) or not.
    dict(name="fo18", index=18, marker=0x50, cat=2,
         reads=[None, (2, 0), (3, 0)], const_b=0.6,
         why="b699 THE CONSTANT-B PROBE, THIRD CONSTANT: fo6 with "
             "B <- mov.f32f32 r0.x, 0.6 (0x99) instead of mul r0.x, r1.x, c4.x"),
    # b700 -- THE CONSTANT RESET.  fo19's B, G and R are all cat1
    # `mov.f32f32 r0.{x,y,z}, c0.x` -- the band's FS constant c0.x is
    # kFsConst[0] = 1/1242 = 0x3a5310e7, which quantises to 0x00, so the
    # box is 0x78000000 (A the 0x78 marker) with no immediate in the B
    # slot.  `reads` is (B, G, R) and each channel is None (no register);
    # `const_c` names the constant component all three read (c0.x = 0).
    dict(name="fo19", index=19, marker=0x78, cat=1,
         reads=[None, None, None], const_c=0,
         why="b700 THE CONSTANT RESET: B,G,R <- mov.f32f32 r0.{x,y,z}, c0.x "
             "(1/1242 -> 0x00), no immediate, marker 0x78"),
    # b701 -- THE DISTINCT-CHANNEL PROBE.  b700 (docs/11 7.273) measured
    # mechanism A with B=G=R=0x00, which cannot separate "G/R follow the
    # previous draw's G/R output" from "G/R follow the previous draw's B
    # output".  fo20 writes the three channels DISTINCT:
    #   B <- c0.x  = 1/1242 -> 0x00   (constant source, cat1)
    #   G <- 0.5   -> 0x80            (immediate, cat1)
    #   R <- 0.75  -> 0xbf            (immediate, cat1)
    # A is the 0x58 marker, used by no other program.  The next pass's fo6
    # reads 0x40bf8000 if the slot read is per-channel, 0x40000000 if G/R
    # follow the previous B.
    dict(name="fo20", index=20, marker=0x58, cat=1,
         reads=[None, None, None], const_c=0,
         imm={1: 0.5, 2: 0.75},
         why="b701 THE DISTINCT-CHANNEL PROBE: B <- c0.x (0x00), "
             "G <- 0.5 (0x80), R <- 0.75 (0xbf), marker 0x58"),
    # b703 -- THE PROGRAM-SWITCH REFERENCE (docs/11 7.278).  fo6's three
    # register reads (r1.x, r2.x, r3.x -> B, G, R) under a marker no other
    # program writes (0x69).  It replaces fo6 in the band's cycle for b703a
    # so that the reference that follows the producer is a DIFFERENT program
    # from b702's: the switch fo20 -> fo21 is visible in the marker byte and
    # in the program name, and fo7 still follows fo21 (a second switch).
    dict(name="fo21", index=21, marker=0x69, cat=2,
         reads=[(1, 0), (2, 0), (3, 0)],
         why="b703 THE PROGRAM-SWITCH REFERENCE: fo6's r1,r2,r3 reads, "
             "marker 0x69"),
]

CONST_IDX = 4      # the physical constant the band's shader reads as "c0"

# The order the band cycles them in, per build, and which one carries the
# verdict.  A build's cycle is a property of the IMAGE, so the verdict asks for
# it by tag rather than assuming the current one: b678's verdict must still
# judge a b678 capture after the table grew.
BUILDS = {
    "b678": dict(ident="b678 DIAG ATTRIB + SAMEDRAW REF",
                 cycle=["fo6", "fo7", "fo8", "fo11"], disc="fo11"),
    # b679's cycle was recorded here as fo12/fo11/fo6/fo12 and the driver's own
    # array is fo12/fo11/fo6/fo11 -- the capture settles it: the ten band draws
    # are fo12, fo11, fo6, fo11 repeating, so the fourth entry is fo11. The
    # table was wrong, not the driver, and the error was invisible because the
    # verdict only needs each program to appear at least once.
    "b679": dict(ident="b679 CAT1 SRC",
                 cycle=["fo12", "fo11", "fo6", "fo11"], disc="fo12"),
    # b680 restores b678's cycle entry for entry. fo12 stays in the program
    # table, unselected: a program that runs is a program whose arm moves, and
    # this boot's one variable is the box measurement, not the cycle.
    "b680": dict(ident="b680 BOX SHAPE",
                 cycle=["fo6", "fo7", "fo8", "fo11"], disc="fo11"),
    # b681 -- the IJ interpolator, band-only: the x/y half of the coordinate
    # mechanism (docs/11 7.237). Same cycle as b680 so every box is directly
    # comparable; the one variable is the pair of fields below, both derived
    # from the XML rather than from the previous build:
    #
    #   clip   0x01bb0000 | (1 << 12)          IJ_PERSP_CENTER  (a3xx.xml 782)
    #   hlsq3  (63<<24)|(63<<16)|(63<<8)|4     IJPERSPCENTERREGID = regid(1,0)
    #                                          (a3xx.xml 1127-1132; regid =
    #                                          4*reg + comp = 4 for r1.x)
    #
    # The two values are properties of the IMAGE, so they live here and the
    # verdict reads them rather than remembering them.
    "b681": dict(ident="b681 IJ PERSP",
                 cycle=["fo6", "fo7", "fo8", "fo11"], disc="fo11",
                 clip=(0x01bb0000 | (1 << 12)),
                 hlsq3=((63 << 24) | (63 << 16) | (63 << 8) | 4)),
    # b682 -- SEPARATE the two fields b681 moved together (docs/11 7.238-239).
    # One variable: keep IJ_PERSP_CENTER, revert the HLSQ_CONTROL_3 regid to
    # 0x3f3f3f3f (no IJ destination = A306_HLSQ3). Same cycle, same geometry.
    #   third slot back at 0x40 -> the regid field is the actor
    #   third slot still 0x00  -> the enable bit alone zeroes it
    "b682": dict(ident="b682 IJ CLIP ONLY",
                 cycle=["fo6", "fo7", "fo8", "fo11"], disc="fo11",
                 clip=(0x01bb0000 | (1 << 12)),
                 hlsq3=((63 << 24) | (63 << 16) | (63 << 8) | 63)),
    # b683 -- b681's IJ pair with b676's viewport transform turned back ON for
    # the band (real viewport, NDC vertices, bits 20/21 clear): clip is
    # A306_D4_CLIP_COORD_B676 (0x018b0000) | bit 12 = 0x018b1000, hlsq3 is
    # b681's regid r1.x (0x3f3f3f04). Prediction: the third slot ramps.
    "b683": dict(ident="b683 TRANSFORM+IJ",
                 cycle=["fo6", "fo7", "fo8", "fo11"], disc="fo11",
                 clip=0x018b1000,
                 hlsq3=((63 << 24) | (63 << 16) | (63 << 8) | 4)),
    # b684 -- THE FRAGMENT COORDINATE'S DESTINATION. HLSQ_CONTROL_1's
    # FRAGCOORDXYREGID named regid(0,0) = r0.x, and in THIS driver r0 is the
    # fragment OUTPUT register (SP_FS_MRT[0].REGID 0, every kOp2FsProgs entry
    # writes r0). b684 names the first input register the programs read in
    # slot order -- r1.x, regid(1,0) = 4 -- and turns the IJ pair off so
    # nothing else names r1.x:
    #   hlsq1  (1<<8)|(4<<16)|(2<<24) = 0x02040100  XY 4 -> r1.x, ZW 2 kept
    #   clip   0x018b0000  = A306_D4_CLIP_COORD_B676, IJ bits clear
    #   hlsq3  0x3f3f3f3f  = A306_HLSQ3 (no IJ destination)
    # Prediction: B = x/1242 over the 64-px window (a column ramp) ->
    # pass_fragcoord_ramp; flat 0x40400000/0x60400000/0x70400000/0xa0400000
    # -> pass_fragcoord_flat_unchanged.
    "b684": dict(ident="b684 FRAGCOORD R1X",
                 cycle=["fo6", "fo7", "fo8", "fo11"], disc="fo11",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24))),
    # b685 -- THE IJ PAIR ON TOP OF b684's FRAGCOORD DESTINATION (docs/11
    # 7.244). b684 moved FRAGCOORDXYREGID to r1.x and the slots became
    # 0x40/0x40/0x40 flat; b681/b682/b683 ran the IJ pair with FRAGCOORD at
    # r0.x (the shader's output) and the third slot read 0.00 flat. b685 is
    # the one combination not yet tried: b681's IJ pair with FRAGCOORD at
    # r1.x.
    #   clip   0x018b1000  = b676's transform clip | bit 12 IJ_PERSP_CENTER
    #   hlsq3  0x3f3f3f04  = IJPERSPCENTERREGID = regid(1,0) = r1.x (b681's)
    #   hlsq1  0x02040100  = b684's, unchanged (XY 4 -> r1.x)
    # The identity string is the prefix of the per-draw witness line.
    "b685": dict(ident="b685 FRAGCOORD R1X+IJ",
                 cycle=["fo6", "fo7", "fo8", "fo11"], disc="fo11",
                 clip=0x018b1000,
                 hlsq3=0x3f3f3f04,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24))),
    # b686 -- THE BAND SAMPLES THE CLIENT'S SURFACE (docs/11 7.246).
    # b671 proved the fragment program is selectable per draw and b672 proved
    # the sampler returns the predicted texel; b681-b685 spent both coordinate
    # levers and no per-fragment coordinate arrives. b686 combines the two
    # halves that were never combined: the band runs fo1 (kIr3SamTex, a
    # FETCH) and the descriptor's subject is the client's surface (the
    # A306_BAND_SUBJECT_SURF switch), with the probe UV scanned from the
    # surface's own non-zero content below row 512.
    #   cycle  ["fo1"] -- one program, no rotation: the sampler.
    #   samtex -- the ten dwords of kIr3SamTex as the driver holds them; the
    #             witness prints the first two, and `verify-samtex` checks
    #             this table against the driver's array.
    "b686": dict(ident="b686 SURFSAMPLE",
                 cycle=["fo1"],
                 samtex=[0x00000000, 0x20244004, 0x00000001, 0x20244005,
                         0x00000009, 0xa0c01f00, 0x00000000, 0x03000000,
                         0x00000000, 0x00000000]),
    # b687 -- THE PROBE TEXELS MUST DIFFER TO DISCRIMINATE THE UV (docs/11
    # 7.248). b686's three probes all returned 0x40404040, so the box could
    # not tell "the UV selected that texel" from "the sampler always reads
    # one texel". b687 changes only the probe selection: probe 0 keeps the
    # first non-zero dword in its third of the rows below 512, probes 1 and
    # 2 prefer the first non-zero dword that DIFFERS from probe 0's (with the
    # b686 first-non-zero fallback). The witness gains `distinct N`; the
    # verdict refuses `uv_not_discriminated` when no probe found a distinct
    # texel, and reads `uv_honoured` only when every box equals its own
    # probe's prediction and at least two distinct predictions were measured.
    "b687": dict(ident="b687 UVDISTINCT",
                 cycle=["fo1"],
                 samtex=[0x00000000, 0x20244004, 0x00000001, 0x20244005,
                         0x00000009, 0xa0c01f00, 0x00000000, 0x03000000,
                         0x00000000, 0x00000000]),
    # b688 -- THE MARKER TEXELS (docs/11 7.249). b687 proved the client's
    # surface below row 512 is uniform (0x40404040), so the scan could not
    # name two different texels. b688 changes no instruction: the driver
    # writes 0x5a5a5a5a at one texel in probe 2's third and 0xa5a5a5a5 at one
    # texel in probe 3's third (probe 1 keeps 0x40404040), flushes the lines
    # to coherency, and lets the b687 scan find them. The witness is the same
    # shape under the b688 UVDMARK name; the verdict adds
    # `invalid_marker_missing` when a distinct probe's prediction is not the
    # marker its probe owns.
    "b688": dict(ident="b688 UVDMARK",
                 cycle=["fo1"],
                 samtex=[0x00000000, 0x20244004, 0x00000001, 0x20244005,
                         0x00000009, 0xa0c01f00, 0x00000000, 0x03000000,
                         0x00000000, 0x00000000]),
    # b689 -- THE STRIP RAMP (docs/11 7.250). b688 proved the UV selects the
    # texel; b689 asks whether the driver can PLACE it. Four constant-UV band
    # draws each paint one 16-column strip of the 64x64 box (screen scissor
    # origin 16*strip, width 16), sampling 0x40404040 / 0x5a5a5a5a /
    # 0xa5a5a5a5 / 0xc3c3c3c3 (b689's MARK3 at (600,512) -- same row as strip
    # 0, different column, so u is isolated as the column selector). No
    # instruction word changes: the band still runs fo1 (kIr3SamTex).
    "b689": dict(ident="b689 STRIPRAMP",
                 cycle=["fo1"],
                 samtex=[0x00000000, 0x20244004, 0x00000001, 0x20244005,
                         0x00000009, 0xa0c01f00, 0x00000000, 0x03000000,
                         0x00000000, 0x00000000]),
    # b690 -- THE PERMUTATION TEST (docs/11 7.251). b689 placed its scissor
    # strips exactly (1024 of 4096, bbox c=16k..16k+15) but returned
    # 0x00000000 / 0x5a5a5a5a / 0x5a5a5a5a / 0x5a5a5a5a for strips 0..3: the
    # last two repeated strip 1's texel. Strip order equalled texel order,
    # so H1 (the 3rd and 4th draw of a pass reuse the 2nd draw's UV) and H2
    # (the fetch of (300,2042) and (600,512) is the one that fails) were
    # confounded. b690 permutes the strip->texel table -- strip 0 ->
    # (300,2042) 0xa5a5a5a5, strip 1 -> (600,512) 0xc3c3c3c3, strip 2 ->
    # (0,512) 0xd8d8d8d8, strip 3 -> (300,1477) 0x5a5a5a5a -- and writes a
    # fourth marker MARK0 0xd8d8d8d8 at (0,512), the first texel of probe
    # 1's scan, so every strip's prediction is a driver-written marker and
    # no longer the client's own dword. No instruction word changes: the
    # band still runs fo1 (kIr3SamTex).
    "b690": dict(ident="b690 PERMUTE",
                 cycle=["fo1"],
                 samtex=[0x00000000, 0x20244004, 0x00000001, 0x20244005,
                         0x00000009, 0xa0c01f00, 0x00000000, 0x03000000,
                         0x00000000, 0x00000000]),
    # b691 -- THE ECHO (docs/11 7.253). b690 showed strips 2 and 3 returned
    # strip 1's texel while strips 0 and 1 returned their own, leaving two
    # worlds: the constant block the FS read was UV[1]'s for draws 3 and 4
    # (a stale constant block), or the block was fresh and the sampler read
    # a stale texel. b691 runs fo13 (kIr3CopyConst, `mov r0 <- c0`) -- a
    # program that samples NOTHING, so the colour IS the constant block the
    # FS read. Same four strips, same scissor, same UV table as b690; the
    # one variable is the fragment program.
    #   cycle      ["fo13"] -- the echo.
    #   copyconst  -- the ten dwords of kIr3CopyConst as the driver holds
    #                 them; the witness prints the first two, and
    #                 `verify-copyconst` checks this table against the
    #                 driver's array.
    "b691": dict(ident="b691 ECHO",
                 cycle=["fo13"],
                 copyconst=[0x00000000, 0x20244000, 0x00000001, 0x20244001,
                            0x00000002, 0x20244002, 0x00000003, 0x20244003,
                            0x00000000, 0x03000000]),
    # b692 -- THE PAGE (docs/11 7.255). b691 measured the echo: strips 2 and 3
    # (draws 3 and 4 of a pass) echoed 0xff803b7b, strip 1's constant block,
    # while strips 0 and 1 echoed their own -- the FS read UV[1]'s block for
    # the last two draws of a pass. b692 asks where that block comes from:
    # the SAME echo stream (fo13, same strips, scissor and UV table as b691),
    # plus one readback line: the CPU page at the offset the FS const load
    # names (gOP2ConstVirt + gOP2C3FsConstOff), read just before the surface
    # submission. One variable: the readback print only -- no instruction
    # word, no strip, no scissor, no UV changes.
    #   ident "b692 PAGE" -- matches the once-per-boot identity line
    #         ("b692 PAGE -- ...") AND the per-draw readback line
    #         ("b692 PAGE band ..."), so the identity survives the ramoops
    #         ring losing the once-per-boot line (b684). The b691 ECHO
    #         witness is still printed in the same boot, so this tag must
    #         stay AFTER b691 in this table: the verdict takes the LAST match.
    #   cycle ["fo13"] -- the echo, unchanged.
    #   copyconst      -- the same ten dwords; the witness is b691's.
    "b692": dict(ident="b692 PAGE",
                 cycle=["fo13"],
                 copyconst=[0x00000000, 0x20244000, 0x00000001, 0x20244001,
                            0x00000002, 0x20244002, 0x00000003, 0x20244003,
                            0x00000000, 0x03000000]),
    # b694 -- THE SAMPLER WITH THE ROTATED BLOCK (docs/11 7.260).
    # b693 measured rot_own: with the constant block at 512 + 128*strip
    # every echo draw read its own block, so the stale delivery was keyed
    # by ADDRESS. b689/b690's strip sampler returned strip 1's texel for
    # strips 2 and 3 because the block sat at the shared address 0. b694 is
    # b690's stream -- fo1 (kIr3SamTex), the client's surface as mip[0], the
    # permuted UV table, the 16-column scissor -- with b693's slot rotation.
    # The witness carries `off` = 512 + 128*strip; identity folded in.
    "b694": dict(ident="b694 ROTATE",
                 cycle=["fo1"],
                 samtex=[0x00000000, 0x20244004, 0x00000001, 0x20244005,
                         0x00000009, 0xa0c01f00, 0x00000000, 0x03000000,
                         0x00000000, 0x00000000]),
    # b695 -- THE REGISTER FOOTPRINT (docs/11 7.262). b684 measured every scan
    # slot flat with HLSQ_CONTROL_1's FRAGCOORD destination at r1.x. Every bind
    # since b343 told the SP FULLREGFOOTPRINT 1 while fd3 derives
    # HALFREGFOOTPRINT(max_half_reg + 1) / FULLREGFOOTPRINT(max_reg + 1) from
    # the program. b695 writes fd3's values (VS 2, FS 4) and runs b684's exact
    # stream: same cycle, same hlsq1/clip/hlsq3, same geometry and viewport.
    # fo7/fo8 read r4..r9, outside a 4-register footprint: they run unchanged
    # and are NOT judged.
    #   fsfp 4, vsfp 2 -- the two FULLREGFOOTPRINT values the witness prints
    #                     and `verify-fp` checks against the driver macros.
    "b695": dict(ident="b695 FOOTPRINT",
                 cycle=["fo6", "fo7", "fo8", "fo11"], disc="fo11",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                 fsfp=4, vsfp=2),
    # b696 -- THE READ-ORDER PROBE + PER-ROW HISTOGRAM (docs/11 7.264).
    # b695 measured fo11's minority as B (slot 0, r1.x) at the rail and R
    # (slot 2, r1.x) at 0x40.  fo14 swaps the two r1.x reads' slots (R first,
    # B last): the rail follows the slot -> R rails; the channel -> B rails.
    # Same clip/hlsq3/hlsq1 and the same footprint (VS 2, FS 4) as b695; the
    # one variable is the program in fo11's cycle slot.
    "b696": dict(ident="b696 ORDER",
                 cycle=["fo6", "fo7", "fo8", "fo14"], disc="fo14",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                 fsfp=4, vsfp=2),
    # b697 -- THE FRAGMENT-OUTPUT ISOLATION (docs/11 7.266).  Two probes, each
    # against a same-height reference in one 4-slot cycle (the band alternates
    # 512/256 per slot, so even slots are 1242x512 and odd slots 1242x256):
    #   slot 0  fo6  @512  reference (b696's 0x40404040, 112/144)
    #   slot 1  fo7  @256  reference (b696's 0x60404040, 119/153)
    #   slot 2  fo15 @512  constant-B: B <- mov.f32f32 r0.x, 0.5 (immediate)
    #   slot 3  fo16 @256  swap: fo7's reads with COLOR_SWAP=3 (XYZW)
    # Everything else is b696's stream: hlsq1 0x02040100, clip 0x018b0000,
    # hlsq3 0x3f3f3f3f, fsfp 4 vsfp 2.
    "b697": dict(ident="b697 ISOLATE",
                 cycle=["fo6", "fo7", "fo15", "fo16"], disc="fo16",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                 fsfp=4, vsfp=2),
    # b698 -- THE CONSTANT-B PROBE WITH AN UNIMPEACHABLE CONSTANT (docs/11
    # 7.267).  b697's capture refused on its references: the slot-0 input
    # byte read 0x80 (621) instead of 0x40 (311) in every band draw of the
    # boot, the documented 621<->311 flip of the FRAGCOORD register.  The
    # b698 verdict judges the references in either state and the probes
    # against the same boot's references; the device variable is one word:
    # fo15's immediate 0.5 (0x80, equal to the 0x80 reference state) becomes
    # fo17's 0.75 (0xbf, equal to neither state and neither rail).  Cycle:
    #   slot 0  fo6  @512  reference
    #   slot 1  fo7  @256  reference
    #   slot 2  fo17 @512  constant-B: B <- mov.f32f32 r0.x, 0.75 (immediate)
    #   slot 3  fo16 @256  swap: fo7's reads with COLOR_SWAP=3 (XYZW)
    "b698": dict(ident="b698 CONSTB75",
                 cycle=["fo6", "fo7", "fo17", "fo16"], disc="fo16",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                 fsfp=4, vsfp=2),
    # b699 -- b698's stream entry for entry; the ONE device variable is the
    # constant-B probe's constant: fo17 (0.75 -> 0xbf, equal to the reference
    # state b698 measured) becomes fo18 (0.6 -> 0x99, equal to none of the
    # reference states measured so far: 0x40, 0x80, 0xbf).
    "b699": dict(ident="b699 CONSTB60",
                 cycle=["fo6", "fo7", "fo18", "fo16"], disc="fo16",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                 fsfp=4, vsfp=2),
    # b700 -- b699's stream with fo16's slot given to fo19: the constant
    # reset (B,G,R <- c0.x = 1/1242 -> 0x00, no immediate).  fo19 is the
    # last draw before the next pass's fo6, so if the references' slot-0
    # read is the previous draw's B output they read 0x00; if it is a
    # state the constant-B immediate writes they stay at fo18's 0x99.
    "b700": dict(ident="b700 CONSTC",
                 cycle=["fo6", "fo7", "fo18", "fo19"], disc="fo19",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                 fsfp=4, vsfp=2),
    # b701 -- b700's stream with fo19's slot given to fo20, the
    # distinct-channel probe: B <- c0.x (0x00), G <- 0.5 (0x80), R <- 0.75
    # (0xbf).  b700 wrote B=G=R=0x00 and so could not separate "G/R follow
    # the previous draw's G/R" from "G/R follow the previous draw's B".
    # The next pass's fo6 reads 0x40bf8000 if the read is per-channel and
    # 0x40000000 if G/R follow the previous B.
    "b701": dict(ident="b701 DISTINCT",
                 cycle=["fo6", "fo7", "fo18", "fo20"], disc="fo20",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                 fsfp=4, vsfp=2),
    # b702 -- b701's stream with ONE change: fo20's band draw is redirected
    # to surface 1 (scanout) instead of surface 2.  The cycle, the programs
    # and the geometry are b701's.  fo6/fo7 (surface 2) read the previous
    # draw on surface 2 (fo18, 0x50bf8099) if the slot read is target-bound,
    # or fo20's 0x58bf8000 if it is the previous draw anywhere.
    "b702": dict(ident="b702 TARGET",
                 cycle=["fo6", "fo7", "fo18", "fo20"], disc="fo20",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                 fsfp=4, vsfp=2),
    # b703a -- THE PROGRAM-SWITCH EXPERIMENT (docs/11 7.278).  b702's stream
    # with ONE change: slot 0's reference is fo21 (r1,r2,r3 reads, marker
    # 0x69) instead of fo6 (same reads, marker 0x40).  The cycle is then
    # fo21/fo7/fo18/fo20 with fo20 still redirected to surface 1, so the
    # transitions under test are fo20 -> fo21 (producer -> reference, a
    # program switch) and fo21 -> fo7 (reference -> reference, a second
    # switch).  fo21's B/G/R are the previous draw's output if the state
    # persists across the switch (STATE_PERSISTED) and 0x00 if the switch
    # cleared it (PROGRAM_SWITCH_RESET).
    "b703": dict(ident="b703 SWITCH",
                 cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                 clip=0x018b0000,
                 hlsq3=0x3f3f3f3f,
                 hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                 fsfp=4, vsfp=2),
    # b703b -- THE PROGRAM RE-DECLARATION EXPERIMENT (docs/11 7.280).
    # b703a's stream with ONE change: the in-stream FS declaration
    # (SP_FS_OBJ_START write + CP_LOAD_STATE FS SHADER + FS CONSTANTS,
    # 34 dwords) is emitted a SECOND time per band draw.  The cycle
    # fo21/fo7/fo18/fo20, the fo20 -> surface 1 redirect, the constants,
    # the geometry and the witnesses are b703a's.  STATE_PERSISTED if the
    # slot read survives the extra declaration; PROGRAM_REDECL_RESET if
    # the declaration clears it.
    "b703b": dict(ident="b703b DECL2",
                  cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                  clip=0x018b0000,
                  hlsq3=0x3f3f3f3f,
                  hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                  fsfp=4, vsfp=2),
    # b703c -- THE HLSQ CONTROL-STATE RELOAD EXPERIMENT (docs/11 7.282).
    # b703a's stream with ONE change: the band's own draw stream re-emits
    # the HLSQ control state (HLSQ_CONTROL_0..3 with the stream's existing
    # values, HLSQ_VS/FS_CONTROL with the bind's values, HLSQ_FLUSH;
    # 10 dwords) immediately after the existing HLSQ_CONTROL_0..3 write.
    # The b703b extra declaration is off, so the cycle fo21/fo7/fo18/fo20,
    # the redirect, the constants and the geometry are b703a's.
    "b703c": dict(ident="b703c HLSQ",
                  cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                  clip=0x018b0000,
                  hlsq3=0x3f3f3f3f,
                  hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                  fsfp=4, vsfp=2),
    # b703d -- THE SHADER-STAGE TRANSITION EXPERIMENT (docs/11 7.284).
    # b703a's stream with ONE change: the band's own draw stream declares
    # the VERTEX stage (SP_VS_OBJ_START + CP_LOAD_STATE VS SHADER +
    # CP_LOAD_STATE VS CONSTANTS, 34 dwords) immediately BEFORE its
    # existing FS declaration, so the submission carries a VS -> FS stage
    # sequence.  b703b's second FS declaration and b703c's HLSQ reload are
    # off.  The cycle fo21/fo7/fo18/fo20, the fo20 -> surface 1 redirect,
    # the constants, the geometry and the witnesses are b703a's.
    # STATE_PERSISTED if the slot read survives the stage declaration;
    # STAGE_TRANSITION_RESET if the declaration clears it.
    "b703d": dict(ident="b703d VS", vs=True,
                  cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                  clip=0x018b0000,
                  hlsq3=0x3f3f3f3f,
                  hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                  fsfp=4, vsfp=2),
    # b703e -- THE STATE-INVALIDATE EXPERIMENT (docs/11 7.286).
    # b703a's stream with ONE change: the band's own draw stream emits
    # CP_INVALIDATE_STATE (0x3b) payload 0x7fff -- the 2-dword packet
    # {hdr 0xc0003b00, pay 0x00007fff} -- immediately after its 2-dword
    # primer and before every state group (before F0).  fd3 emits it as the
    # first packet of every batch (fd3_emit.c:821).  b703b/c/d are off.
    # STATE_PERSISTED if the slot read survives the invalidate;
    # INVALIDATE_RESET if the invalidate clears it.
    "b703e": dict(ident="b703e INV", inv=True,
                  cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                  clip=0x018b0000,
                  hlsq3=0x3f3f3f3f,
                  hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                  fsfp=4, vsfp=2),
    # b703f -- THE SP_FS_CTRL_REG1 EXPERIMENT (docs/11 7.288).
    # b703a's stream with ONE change: the band's own draw stream writes
    # SP_FS_CTRL_REG1 (0x22e1) immediately before its existing FS
    # declaration, with fd3's value for the program's declared constant
    # length: CONSTLENGTH 5, CONSTFOOTPRINT 6 (= constlen + 1), HALFPRECVAROFFSET
    # 63 (fd3_program.c:353-356).  The driver's bind writes CONSTLENGTH 4,
    # CONSTFOOTPRINT 5 (A306_CONSTLEN / A306_CONSTLEN + 1) and the band's
    # own stream has never written 0x22e1 at all.  b703b/c/d/e are OFF.
    # STATE_PERSISTED if the slot read survives the write;
    # FOOTPRINT_RESET if the write clears it.
    "b703f": dict(ident="b703f FP", fp=True,
                  cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                  clip=0x018b0000,
                  hlsq3=0x3f3f3f3f,
                  hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                  fsfp=4, vsfp=2),
    # b703d2 -- THE VS-ONLY DRAW (docs/11 7.290).
    # b703a's stream with ONE change: immediately before the band's own
    # CP_DRAW_INDX, the submission carries a VS-only (no-FS) draw -- fd3's
    # binning-branch fragment state (SP_SP_CTRL.BINNING, SP_FS_LENGTH 0,
    # SP_FS_CTRL_REG0 0x2, SP_FS_CTRL_REG1 0, SP_FS_OBJ_OFFSET 128<<16), the
    # colour pipe off (GRAS_SC_CONTROL RB_TILING_PASS, RB_RENDER_CONTROL
    # DISABLE_COLOR_PIPE), the band's own vertices with no fragment program,
    # CP_WAIT_FOR_IDLE, and then the restore of the band's own state (the
    # bind's SP_FS_* words and the stream's FS declaration re-emitted).
    # b703b/c/d/e/f are OFF.  STATE_PERSISTED if the slot read survives the
    # no-FS draw; STAGE_TRANSITION_RESET if it clears it.
    "b703d2": dict(ident="b703d2 VSO", vso=True,
                   cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                   clip=0x018b0000,
                   hlsq3=0x3f3f3f3f,
                   hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                   fsfp=4, vsfp=2),
    # b703g -- THE VS-ONLY DRAW AS ITS OWN SUBMISSION (docs/11 7.295).
    # b703d2 attempt 3's 65-dword block (13-dw binning-branch FS state +
    # VS-only CP_DRAW_INDX + CP_WAIT_FOR_IDLE + 46-dw restore), moved out of
    # the band's draw stream into a submission of its own: drawSurface()'s
    # band branch calls drawInto(..., "vso", ...) before the band's own
    # drawInto; the "vso" stream carries the band state plus the block and no
    # second draw, and the band's draw is the next submission (b703a's stream
    # byte for byte).  STATE_PERSISTED if the slot read survives the no-FS
    # draw; STAGE_TRANSITION_RESET if it clears it.
    "b703g": dict(ident="b703g VSO", vso=True,
                  cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                  clip=0x018b0000,
                  hlsq3=0x3f3f3f3f,
                  hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                  fsfp=4, vsfp=2),
    # b703h -- THE VS-ONLY DRAW IN ITS OWN SUBMISSION WITH NO RESTORE
    # (docs/11 7.297).  b703g's "vso" submission with the 46-dw restore
    # compiled out: VSO state (13 dw) + VS-only CP_DRAW_INDX (4 dw) + the
    # block's CP_WAIT_FOR_IDLE (2 dw) + F2 + the stream's own tail (204 dw);
    # no `b703h RST prog` witness exists in this build.  The band's draw is
    # the next submission, b703a's stream byte for byte.
    "b703h": dict(ident="b703h VSO", vso=True, norst=True,
                  cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                  clip=0x018b0000,
                  hlsq3=0x3f3f3f3f,
                  hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                  fsfp=4, vsfp=2),
    # b703i -- THE VS-ONLY DRAW IN ITS OWN SUBMISSION WITH ONLY THE TWO SP
    # REGISTERS THE BAND'S STREAM DOES NOT WRITE RESTORED (docs/11 7.299).
    # b703h's "vso" submission (VSO state 13 dw + VS-only CP_DRAW_INDX 4 dw +
    # the block's CP_WAIT_FOR_IDLE 2 dw, F2, tail = 204 dw) plus 4 dw:
    # SP_SP_CTRL <- 0x00100000 (stateProbe's SLEEPMODE 1) and SP_FS_LENGTH
    # <- 5 (A306_FS_LEN_NOW) after the block's wait; the "vso" stream is 208
    # dw.  The 46-dw restore and its `RST prog` witness stay compiled out;
    # the new witness is `b703i RST2 prog <name> dw 4 spc 0x00100000 len 5`.
    "b703i": dict(ident="b703i VSO", vso=True, norst=True, rst2=True,
                  cycle=["fo21", "fo7", "fo18", "fo20"], disc="fo20",
                  clip=0x018b0000,
                  hlsq3=0x3f3f3f3f,
                  hlsq1=((1 << 8) | (4 << 16) | (2 << 24)),
                  fsfp=4, vsfp=2),
}
DEFAULT_BUILD = "b703i"


def build(tag=None):
    return BUILDS[tag or DEFAULT_BUILD]


def prog_named(name):
    for p in PROGS:
        if p["name"] == name:
            return p
    raise KeyError(name)


def read_instr(cat, dst_comp, s_reg, s_comp):
    """One channel read, in the category the program asks for."""
    if cat == 1:
        return mov_gpr(0, dst_comp, s_reg, s_comp)
    return mul(0, dst_comp, s_reg, s_comp, CONST_IDX, 0)


def program(p):
    """The ten dwords of one program, from its `reads` triple and category."""
    b, g, r = p["reads"]
    cat = p.get("cat", 2)
    # b696: `order` is the destination component each SLOT writes, in slot
    # order.  Default [0,1,2] is the B,G,R order every program before fo14
    # used; fo14 writes R,G,B.  `reads` is always (B, G, R).
    order = p.get("order", [0, 1, 2])
    if sorted(order) != [0, 1, 2]:
        raise ValueError("order %r is not a permutation of B,G,R" % (order,))
    src = {0: b, 1: g, 2: r}
    imm = p.get("imm", {})
    out = []
    for comp in order:
        # b701 -- a channel can be an immediate of its OWN (fo20: G <- 0.5,
        # R <- 0.75) while another is a constant source (B <- c0.x).  The
        # per-channel map is `imm`; `const_b` stays as the single-channel
        # shorthand the earlier probes use.
        if comp in imm:
            out += list(mov_imm(0, comp, imm[comp]))
            continue
        # b697: a channel can be an immediate instead of a register read
        # (fo15's B slot).  The instruction is the cat1 mov-imm form fo2 uses.
        if comp == 0 and "const_b" in p:
            out += list(mov_imm(0, 0, p["const_b"]))
            continue
        # b700: a channel can be a constant source instead of a register
        # (fo19's three channels, all mov.f32f32 r0.{x,y,z}, c0.x).
        if src[comp] is None:
            out += list(mov_const(0, comp, p.get("const_c", 0), 0))
            continue
        reg, scomp = src[comp]
        out += list(read_instr(cat, comp, reg, scomp))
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
    if cmd == "movgpr":
        a = [int(x, 0) for x in argv[2:]]
        while len(a) < 4:
            a.append(0)
        lo, hi = mov_gpr(*a[:4])
        print("0x%08x 0x%08x" % (lo, hi))
        return 0
    if cmd == "progs":
        for p in PROGS:
            bsrc = ("imm %g" % p["const_b"]) if "const_b" in p else \
                ("r%d" % p["reads"][0][0] if p["reads"][0] is not None else
                 "c%d" % p.get("const_c", 0))
            gsrc = "r%d" % p["reads"][1][0] if p["reads"][1] is not None \
                else "c%d" % p.get("const_c", 0)
            rsrc = "r%d" % p["reads"][2][0] if p["reads"][2] is not None \
                else "c%d" % p.get("const_c", 0)
            print("/* %s: marker 0x%02x, cat %d, B<-%s G<-%s R<-%s */" % (
                p["name"], p["marker"], p.get("cat", 2), bsrc, gsrc, rsrc))
            w = program(p)
            for i in range(0, 10, 2):
                print("\t0x%08xU, 0x%08xU," % (w[i], w[i + 1]))
        return 0
    if cmd == "words":
        # b697: the ten dwords of one program, so a verdict can check the
        # driver's log against the rules' output instead of a second literal.
        for p in PROGS:
            if p["name"] == argv[2]:
                print(" ".join("0x%08x" % x for x in program(p)))
                return 0
        print("unknown program %r" % argv[2])
        return 2
    if cmd == "swap":
        # b697: the cycle programs whose draw carries a non-zero
        # RB_MRT[0].BUF_INFO.COLOR_SWAP, as "name value" lines.
        b = build(argv[2] if len(argv) > 2 else None)
        for name in b["cycle"]:
            q = prog_named(name)
            if "swap" in q:
                print("%s %u" % (name, q["swap"]))
        return 0
    if cmd == "cat":
        for p in PROGS:
            if p["name"] == argv[2]:
                print(p.get("cat", 2))
                return 0
        print("unknown program %r" % argv[2])
        return 2
    if cmd == "build":
        print(build(argv[2] if len(argv) > 2 else None)["ident"])
        return 0
    if cmd == "builds":
        # tag|identity -- the verdict identifies a capture by the line the
        # image prints about itself, so the tag is never an assumption.
        for tag in BUILDS:
            print("%s|%s" % (tag, BUILDS[tag]["ident"]))
        return 0
    if cmd == "control":
        # the cat2 program with the discriminator's own `reads`, if the
        # discriminator is cat1 -- the same-boot control for b679
        b = build(argv[2] if len(argv) > 2 else None)
        d = prog_named(b["disc"])
        if d.get("cat", 2) != 1:
            return 0
        for name in b["cycle"]:
            q = prog_named(name)
            if q["name"] != d["name"] and q.get("cat", 2) == 2 and \
                    q["reads"] == d["reads"]:
                print(q["name"])
                return 0
        return 0
    if cmd == "markers":
        for p in PROGS:
            print("%s 0x%02x" % (p["name"], p["marker"]))
        return 0
    if cmd == "reads":
        # name marker B G R -- the registers each program must be decoded to
        # (b697: a channel written from an immediate has no register, printed
        # as `-`).
        for p in PROGS:
            b, g, r = p["reads"]
            print("%s 0x%02x %s %s %s" % (
                p["name"], p["marker"],
                "-" if b is None else b[0],
                "-" if g is None else g[0],
                "-" if r is None else r[0]))
        return 0
    if cmd == "subjects":
        # name marker excl[,excl]  -- what the verdict may treat as a subject.
        # Only programs the JUDGED IMAGE can run: a marker the image cannot
        # write is not a subject of that capture, and treating it as one would
        # turn an unrelated pixel into a misattribution.
        cyc = build(argv[2] if len(argv) > 2 else None)["cycle"]
        for p in PROGS:
            if p["name"] not in cyc:
                continue
            ex = ",".join("0x%08x" % x for x in p.get("exclude", []))
            print("%s 0x%02x %s" % (p["name"], p["marker"], ex or "-"))
        return 0
    if cmd == "cycle":
        print(" ".join(build(argv[2] if len(argv) > 2 else None)["cycle"]))
        return 0
    if cmd == "ij":
        # b681: the two field values the build's witness line must carry.
        # Prints nothing and exits 1 for a build that has no IJ change, so a
        # verdict cannot read an absent expectation as a satisfied one.
        b = build(argv[2] if len(argv) > 2 else None)
        if "clip" in b and "hlsq3" in b:
            print("0x%08x 0x%08x" % (b["clip"], b["hlsq3"]))
            return 0
        return 1
    if cmd == "hlsq1":
        # b684: the HLSQ_CONTROL_1 value the build's witness must carry.
        # Absent -> exit 1, so a verdict cannot read an absent expectation as
        # a satisfied one.
        b = build(argv[2] if len(argv) > 2 else None)
        if "hlsq1" in b:
            print("0x%08x" % b["hlsq1"])
            return 0
        return 1
    if cmd == "vsdecl":
        # b703d: the two block sizes the band's VS stage declaration witness
        # must carry, derived from the packet emitters' own arithmetic:
        # type0(1 value) = 2 dwords, CP_LOAD_STATE with d payload dwords =
        # 3 + d (op2_c3_load_state: packet word + 2 header + payload).  The
        # VS block is 2 + (3+10) + (3+16) = 34; the FS block that follows it
        # is the same 2 + 13 + 19 = 34.  Absent -> exit 1.
        b = build(argv[2] if len(argv) > 2 else None)
        if b.get("vs"):
            vs = 2 + (3 + 10) + (3 + 16)
            fs = 2 + (3 + 10) + (3 + 16)
            print("%u %u" % (vs, fs))
            return 0
        return 1
    if cmd == "fpdecl":
        # b703f: the SP_FS_CTRL_REG1 word the band's draw stream must carry,
        # derived field by field: fp->constlen from the highest constant
        # dword index the build's programs name (vec4 = dw / 4, constlen =
        # vec4 + 1; ir3_const.h bounds regid < constlen * 4), then fd3's
        # formula CONSTLENGTH(constlen) | CONSTFOOTPRINT(MAX2(constlen+1,0))
        # | HALFPRECVAROFFSET(63) (fd3_program.c:353-356).  The driver's
        # bind word is the same formula at A306_CONSTLEN (4): CONSTLENGTH 4,
        # CONSTFOOTPRINT 5.  Prints "dw reg word constlen footprint
        # initout halfprec bindword"; absent -> exit 1.
        b = build(argv[2] if len(argv) > 2 else None)
        if not b.get("fp"):
            return 1
        maxdw = 0
        for name in b["cycle"]:
            w = program(prog_named(name))
            for i in range(0, len(w) - 2, 2):
                lo, hi = w[i], w[i + 1]
                cat = (hi >> 29) & 7
                if cat == 2:
                    s2 = (lo >> 16) & 0xffff
                    if s2 & CONST_MARKER:
                        maxdw = max(maxdw, s2 & 0x7ff)
                elif cat == 1 and ((hi >> 21) & 3) == 1:
                    maxdw = max(maxdw, lo & 0x7ff)
        constlen = maxdw // 4 + 1
        footprint = constlen + 1
        halfprec = 63
        word = ((constlen & 0x3ff) | ((footprint & 0x3ff) << 10) |
                (halfprec << 24))
        bindword = ((4 & 0x3ff) | (5 << 10) | (63 << 24))
        print("%u 0x%04x 0x%08x %u %u %u %u 0x%08x" % (
            2, 0x22e1, word, constlen, footprint, 0, halfprec, bindword))
        return 0
    if cmd == "invdecl":
        # b703e: the 2-dword CP_INVALIDATE_STATE packet the band's draw
        # stream must carry, derived from the type3 header macro
        # (CP_TYPE3_PKT | ((cnt-1) << 16) | ((op & 0xff) << 8), op 0x3b,
        # cnt 1) and the payload fd3 emits (0x7fff), and the ring offset at
        # which it sits: the primer is type0(1 value) = 2 dwords, so the
        # header is at 2.  Prints "dw hdr pay at"; absent -> exit 1.
        b = build(argv[2] if len(argv) > 2 else None)
        if b.get("inv"):
            hdr = (3 << 30) | ((1 - 1) << 16) | ((0x3b & 0xff) << 8)
            print("%u 0x%08x 0x%08x %u" % (2, hdr, 0x00007fff, 2))
            return 0
        return 1
    if cmd == "hlsqreload":
        # b703c: the six HLSQ control-state values the extra in-stream reload
        # must carry, derived from the build's own hlsq1/hlsq3 and the
        # driver's constants (A306_HLSQ0, A306_HLSQ2, A306_CONSTLEN 4,
        # A306_INSTRLEN 5, A306_FS_CONST_BASE_VEC4 128).  Absent -> exit 1,
        # so a verdict cannot read an absent expectation as a satisfied one.
        b = build(argv[2] if len(argv) > 2 else None)
        if "hlsq1" in b and "hlsq3" in b:
            h0 = (1 << 4) | (1 << 6) | (1 << 9) | (1 << 29)
            h2 = (63 << 2) | (31 << 26)
            cl, il = 4, 5
            vs = (cl & 0x3ff) | (0 << 12) | ((il & 0xff) << 24)
            fs = (cl & 0x3ff) | (128 << 12) | ((il & 0xff) << 24)
            print("0x%08x 0x%08x 0x%08x 0x%08x 0x%08x 0x%08x" % (
                h0, b["hlsq1"], h2, b["hlsq3"], vs, fs))
            return 0
        return 1
    if cmd == "vsodecl":
        # b703d2: the VS-only draw's state block and its restore, derived
        # field by field from the XML bit positions and the driver's own
        # packet arithmetic.  Prints "vsodw rstdw spc_vso len_vso c0_vso
        # c1_vso off_vso sc_vso spc_rst len_rst c0_rst c1_rst off_rst fs_dw
        # rbrc_coord rbrc_dis"; absent -> exit 1, so a verdict cannot read
        # an absent expectation as a satisfied one.
        b = build(argv[2] if len(argv) > 2 else None)
        if not b.get("vso"):
            return 1
        # SP_SP_CTRL_REG (0x22c0): BINNING 19, SLEEPMODE 20:21 (a3xx.xml)
        spc_vso = (1 << 19) | (1 << 20)
        len_vso = 0
        # SP_FS_CTRL_REG0: THREADMODE(MULTI=0) | INSTRBUFFERMODE(BUFFER=1)
        c0_vso = (0 << 0) | (1 << 1)
        c1_vso = 0
        # SP_FS_OBJ_OFFSET_REG: CONSTOBJECTOFFSET(128) | SHADEROBJOFFSET(0)
        off_vso = (128 << 16) | (0 << 25)
        # GRAS_SC_CONTROL: RENDER_MODE(RB_TILING_PASS=1) at 4:7, MSAA_ONE=0
        sc_vso = (1 << 4) | (0 << 8)
        # RB_RENDER_CONTROL: DISABLE_COLOR_PIPE 12, ALPHA_TEST_FUNC(NEVER)=0
        rbrc_dis = (1 << 12)
        # the restore: drawPrepare's SP_SP_CTRL (SLEEPMODE 1), A306_FS_LEN_NOW
        spc_rst = (1 << 20)
        len_rst = 5
        # the bind's FS_CTRL_REG0: op2_fs_ctrl0_mode() CACHE|CACHEINVALID = 4
        # (op2_band_fs_put raises gOP2FsCacheInv before every band draw),
        # THREADSIZE(FOUR_QUADS)=1 at bit 4, FULLFOOTPRINT from the build,
        # INOUTREGOVERLAP 18, THREADSIZE 20, SUPERTHREADMODE 21, LENGTH 5.
        c0_rst = ((0 << 0) | (0 << 1) | (1 << 2) | (1 << 4) |
                  (b["fsfp"] << 10) | (1 << 18) | (1 << 20) | (1 << 21) |
                  ((5 & 0xff) << 24))
        c1_rst = ((4 & 0x3ff) | (5 << 10) | (63 << 24))
        off_rst = (128 << 16) | (0 << 25)
        # the two FS loads: CP_LOAD_STATE is 3 + dwords
        fs_dw = (3 + 10) + (3 + 16)
        rbrc_coord = 0x0003c000
        vsodw = 2 + 2 + 3 + 2 + 2 + 2
        rstdw = 2 + 2 + 3 + 3 + fs_dw + 2 + 2
        print("%u %u 0x%08x %u 0x%08x 0x%08x 0x%08x 0x%08x 0x%08x %u "
              "0x%08x 0x%08x 0x%08x %u 0x%08x 0x%08x" % (
                  vsodw, rstdw, spc_vso, len_vso, c0_vso, c1_vso,
                  off_vso, sc_vso, spc_rst, len_rst, c0_rst, c1_rst,
                  off_rst, fs_dw, rbrc_coord, rbrc_dis))
        return 0
    if cmd == "verify-ij":
        return verify_ij()
    if cmd == "fp":
        # b695: the two FULLREGFOOTPRINT values the build's witness must carry.
        # Prints "fsfp vsfp"; absent -> exit 1, so a verdict cannot read an
        # absent expectation as a satisfied one.
        b = build(argv[2] if len(argv) > 2 else None)
        if "fsfp" in b and "vsfp" in b:
            print("%u %u" % (b["fsfp"], b["vsfp"]))
            return 0
        return 1
    if cmd == "verify-fp":
        return verify_fp()
    if cmd == "samtex":
        # b686: the two instruction dwords the sampler witness must carry.
        # Absent -> exit 1, so a verdict cannot read an absent expectation as
        # a satisfied one.
        b = build(argv[2] if len(argv) > 2 else None)
        if "samtex" in b:
            print("0x%08x 0x%08x" % (b["samtex"][0], b["samtex"][1]))
            return 0
        return 1
    if cmd == "verify-samtex":
        return verify_samtex()
    if cmd == "copyconst":
        # b691: the two instruction dwords the echo witness must carry.
        # Absent -> exit 1, so a verdict cannot read an absent expectation
        # as a satisfied one.
        b = build(argv[2] if len(argv) > 2 else None)
        if "copyconst" in b:
            print("0x%08x 0x%08x" % (b["copyconst"][0], b["copyconst"][1]))
            return 0
        return 1
    if cmd == "verify-copyconst":
        return verify_copyconst()
    if cmd == "disc":
        print(build(argv[2] if len(argv) > 2 else None)["disc"])
        return 0
    if cmd == "verify-cat1":
        return verify_cat1()
    if cmd == "check":
        return check(argv[2] if len(argv) > 2 else
                     "xnu/iokit/Kernel/arm/OP2GPU8916.cpp")
    print("unknown command %r" % cmd)
    return 2


def xml_patterns(bitset, path="ref/mesa-22.3.6/ir3-cat1.xml"):
    """Every <pattern> inside one bitset, as (low, high, bitstring).

    Read from the reference file, not from this module: the point of the check
    below is that the WORD obeys the XML, not that two copies of my own
    reasoning agree with each other.
    """
    try:
        src = open(path).read()
    except OSError:
        return None
    at = src.find('<bitset name="%s"' % bitset)
    if at < 0:
        return None
    body = src[at:src.find("</bitset>", at)]
    out = []
    for m in re.finditer(r'<pattern(?:\s+pos="(\d+)")?\s+low="(\d+)"\s+'
                         r'high="(\d+)"\s*>([01x]+)</pattern>', body):
        out.append((int(m.group(2)), int(m.group(3)), m.group(4)))
    for m in re.finditer(r'<pattern\s+pos="(\d+)"\s*>([01x])</pattern>', body):
        out.append((int(m.group(1)), int(m.group(1)), m.group(2)))
    return out


def xml_conforms(word, patterns):
    """The word's bits at every position the XML pins, and the pinned value."""
    faults = []
    for low, high, want in patterns:
        got = (word >> low) & ((1 << (high - low + 1)) - 1)
        for i, ch in enumerate(reversed(want)):
            if ch == "x":
                continue
            if ((got >> i) & 1) != int(ch):
                faults.append("bit %d is %d, XML pins %s" % (low + i,
                                                             (got >> i) & 1, ch))
    return faults


def verify_cat1():
    """Independently re-derive the cat1 source field, bit by bit.

    This does NOT call mov_gpr or regid to check their own output.  It extracts
    the fields out of the produced words the way ir3-cat1.xml describes them
    and compares against the table, so an error in the packing shows up here
    instead of on the device.

    What it establishes, per cat1 program:
      1. the three read instructions are cat1 (bits 61:63 == 001);
      2. their source FORM is GPR (bits 53:54 == 00) -- the b679 variable;
      3. OPC is mov (bits 57:58 == 00);
      4. bits 8:31 of the low dword are zero, so the source field is the
         8-bit #reg-gpr and nothing else;
      5. that field decomposes to exactly (register, component) from the
         table -- GPR = bits 2:7, SWIZ = bits 0:1;
      6. DST decomposes to r0.<channel> for the channel the table names;
      7. SRC_TYPE == DST_TYPE == f32, so the move is a bit copy;
      8. the word differs from the MEASURED immediate form of the same
         instruction in bits 53:54 and in nothing else;
      9. cat1's source field and cat2's SRC1 field carry the same integer for
         the same register, which is what makes fo11 and fo12 comparable.
    """
    bad = 0
    pat_mov = xml_patterns("#instruction-cat1-mov")
    pat_gpr = xml_patterns("mov-gpr")
    if pat_mov is None or pat_gpr is None:
        print("!! cannot read ir3-cat1.xml, so the words cannot be checked "
              "against the reference at all")
        return 2
    for p in PROGS:
        if p.get("cat", 2) != 1:
            continue
        w = program(p)
        if "const_c" in p:
            # b700 -- fo19: the cat1 mov with a CONSTANT source.  Its three
            # channel instructions have source form 01 (bits 53:54), the
            # #reg-const c0.x in bits 0:10, bits 11:31 zero, dst r0.{x,y,z},
            # types f32/f32; it differs from the measured immediate form in
            # bits 53:54 and nothing else; and it obeys mov-const's XML bits.
            pat_const = xml_patterns("mov-const")
            if pat_const is None:
                print("!! cannot read mov-const from ir3-cat1.xml")
                return 2
            for i in range(3):
                lo, hi = w[2 * i], w[2 * i + 1]
                where = "%s instr %d (B,G,R)" % (p["name"], i)
                cat = (hi >> 29) & 0x7
                opc = (hi >> 25) & 0x3
                form = (hi >> 21) & 0x3
                dst_type = (hi >> 14) & 0x7
                src_type = (hi >> 18) & 0x7
                dst = hi & 0xFF
                if cat != 1:
                    print("!! %-18s cat %d, not 1" % (where, cat)); bad += 1
                if opc != 0:
                    print("!! %-18s OPC %02b, not 00 (mov)" % (where, opc)); bad += 1
                if form != 1:
                    print("!! %-18s source form %02b, not 01 (const)" %
                          (where, form)); bad += 1
                if lo != regid(p.get("const_c", 0), 0):
                    print("!! %-18s source 0x%08x, not #reg-const c%d.x" %
                          (where, lo, p.get("const_c", 0))); bad += 1
                if dst != ((0 << 2) | i):
                    print("!! %-18s DST 0x%02x, not r0.%s" %
                          (where, dst, "xyzw"[i])); bad += 1
                if dst_type != 1 or src_type != 1:
                    print("!! %-18s types dst %d src %d, not f32/f32" %
                          (where, dst_type, src_type)); bad += 1
                _, imm_hi = mov_imm(0, i, 0.0)
                diff = hi ^ imm_hi
                if diff & ~(0x3 << 21):
                    print("!! %-18s differs from the measured immediate form "
                          "outside bits 53:54: 0x%08x" % (where, diff)); bad += 1
                w64 = (hi << 32) | lo
                for f in xml_conforms(w64, pat_const):
                    print("!! %-18s violates mov-const: %s" % (where, f))
                    bad += 1
            alpha = w[6]
            got = int(round(struct.unpack("<f", struct.pack("<I", alpha))[0] * 255.0))
            if got != p["marker"]:
                print("!! %-18s alpha immediate 0x%08x quantises to 0x%02x, not "
                      "the marker 0x%02x" % (p["name"], alpha, got, p["marker"]))
                bad += 1
            if not bad:
                print("ok %-12s cat1 CONST source verified: bits 53:54=01, "
                      "OPC=00, src = #reg-const c%d.x, dst r0.xyz, f32/f32, "
                      "one field away from the measured immediate word"
                      % (p["name"], p.get("const_c", 0)))
            continue
        for i, (reg, comp) in enumerate(p["reads"]):
            lo, hi = w[2 * i], w[2 * i + 1]
            where = "%s instr %d (B,G,R)" % (p["name"], i)
            cat = (hi >> 29) & 0x7
            opc = (hi >> 25) & 0x3
            form = (hi >> 21) & 0x3
            dst_type = (hi >> 14) & 0x7
            src_type = (hi >> 18) & 0x7
            dst = hi & 0xFF
            src = lo & 0xFF
            gpr = (src >> 2) & 0x3F
            swiz = src & 0x3
            if cat != 1:
                print("!! %-18s cat %d, not 1" % (where, cat)); bad += 1
            if form != 0:
                print("!! %-18s source form %02b, not 00 (GPR)" %
                      (where, form)); bad += 1
            if opc != 0:
                print("!! %-18s OPC %02b, not 00 (mov)" % (where, opc)); bad += 1
            if (lo >> 8) != 0:
                print("!! %-18s low dword has bits above 7 set (0x%08x), so the "
                      "source is not an 8-bit #reg-gpr" % (where, lo)); bad += 1
            if (gpr, swiz) != (reg, comp):
                print("!! %-18s source decomposes to r%d.%d, table says r%d.%d"
                      % (where, gpr, swiz, reg, comp)); bad += 1
            if dst != ((0 << 2) | i):
                print("!! %-18s DST 0x%02x, not r0.%s" %
                      (where, dst, "xyzw"[i])); bad += 1
            if dst_type != 1 or src_type != 1:
                print("!! %-18s types dst %d src %d, not f32/f32" %
                      (where, dst_type, src_type)); bad += 1
            # 8. the ONLY difference from the measured immediate form is inside
            #    bits 53:54.  The immediate form has that field == 10b, so
            #    clearing it changes bit 22 only -- the claim to check is
            #    "nothing OUTSIDE the field moved", not "both bits flipped".
            _, imm_hi = mov_imm(0, i, 0.0)
            diff = hi ^ imm_hi
            if diff & ~(0x3 << 21):
                print("!! %-18s differs from the measured immediate form "
                      "outside bits 53:54: 0x%08x" % (where, diff)); bad += 1
            if ((imm_hi >> 21) & 0x3) != 2:
                print("!! %-18s the immediate form's field is %02b, not 10" %
                      (where, (imm_hi >> 21) & 0x3)); bad += 1
            # 9. the same #reg-gpr through cat2
            c2_lo, _ = mul(0, i, reg, comp, CONST_IDX, 0)
            if (c2_lo & 0xFF) != src:
                print("!! %-18s cat2 SRC1 0x%02x != cat1 SRC 0x%02x for r%d"
                      % (where, c2_lo & 0xFF, src, reg)); bad += 1
            # 10. and the word must obey the reference XML's own pinned bits.
            #     The XML describes a 64-BIT instruction, so the patterns are
            #     in 64-bit coordinates and the word handed to it must be the
            #     whole instruction -- `mov-gpr` pins bits 8:31 (the low dword,
            #     i.e. the source field's neighbours) and bits 53:54 (the high
            #     dword, the source form).
            w64 = (hi << 32) | lo
            for f in xml_conforms(w64, pat_gpr):
                print("!! %-18s violates mov-gpr: %s" % (where, f))
                bad += 1
            for f in xml_conforms(w64, pat_mov):
                print("!! %-18s violates #instruction-cat1-mov: %s"
                      % (where, f)); bad += 1
        # the marker still has to be the marker after quantisation
        alpha = w[6]
        got = int(round(struct.unpack("<f", struct.pack("<I", alpha))[0] * 255.0))
        if got != p["marker"]:
            print("!! %-18s alpha immediate 0x%08x quantises to 0x%02x, not the "
                  "marker 0x%02x" % (p["name"], alpha, got, p["marker"]))
            bad += 1
        if not bad:
            print("ok %-12s cat1 GPR source verified: bits 53:54=00, OPC=00, "
                  "src = #reg-gpr(reg,comp), dst r0.xyz, f32/f32, one field "
                  "away from the measured immediate word" % p["name"])
    if bad:
        print("verify-cat1: %d fault(s)" % bad)
        return 1
    return 0


def verify_ij(src="xnu/iokit/Kernel/arm/OP2GPU8916.cpp",
              xml="ref/mesa-22.3.6/a3xx.xml"):
    """b681 -- re-derive the two IJ constants from a3xx.xml, bit by bit.

    This does NOT trust the table in BUILDS or the C literals: it reads the
    two bitsets out of the reference XML and checks the driver's numbers
    against them.  It establishes:
      1. IJ_PERSP_CENTER is bit 12 of GRAS_CL_CLIP_CNTL (0x2040) and the
         b681 clip value differs from the b654 value in that bit and no other;
      2. IJPERSPCENTERREGID is bits 0:7 of HLSQ_CONTROL_3_REG (0x2203), the
         b681 value carries regid(1,0) = 4 there and leaves the other three
         fields exactly as A306_HLSQ3 has them (63 = none);
      3. the build table's `clip`/`hlsq3` equal the values the driver holds.
    """
    bad = 0
    try:
        x = open(xml).read()
    except OSError as exc:
        print("!! cannot read %s: %s" % (xml, exc))
        return 2
    try:
        s = open(src).read()
    except OSError as exc:
        print("!! cannot read %s: %s" % (src, exc))
        return 2

    def field(regname, fieldname):
        at = x.find('name="%s"' % regname)
        if at < 0:
            return None
        end = x.find("</reg32>", at)
        body = x[at:end]
        m = re.search(r'<bitfield name="%s"(?: pos="(\d+)"| low="(\d+)" '
                      r'high="(\d+)")' % fieldname, body)
        if not m:
            return None
        if m.group(1) is not None:
            return (int(m.group(1)), int(m.group(1)))
        return (int(m.group(2)), int(m.group(3)))

    ijbit = field("GRAS_CL_CLIP_CNTL", "IJ_PERSP_CENTER")
    ijreg = field("HLSQ_CONTROL_3_REG", "IJPERSPCENTERREGID")
    if ijbit is None or ijreg is None:
        print("!! a3xx.xml does not carry IJ_PERSP_CENTER / "
              "IJPERSPCENTERREGID where this check looks")
        return 2

    def define(name):
        m = re.search(r"^#define\s+%s\s+(.+?)\s*$" % re.escape(name), s, re.M)
        if not m:
            return None
        try:
            return int(eval(m.group(1).replace("U", ""), {"__builtins__": {}}))
        except Exception:
            return None

    clip0 = define("A306_D4_CLIP_COORD")
    clip1 = define("A306_D4_CLIP_COORD_B681")
    h3 = define("A306_HLSQ3")
    h3b = define("A306_HLSQ3_B681")
    clip2 = define("A306_D4_CLIP_COORD_B682")
    h3c = define("A306_HLSQ3_B682")
    for nm, v in (("A306_D4_CLIP_COORD", clip0),
                  ("A306_D4_CLIP_COORD_B681", clip1),
                  ("A306_HLSQ3", h3), ("A306_HLSQ3_B681", h3b),
                  ("A306_D4_CLIP_COORD_B682", clip2),
                  ("A306_HLSQ3_B682", h3c)):
        if v is None:
            print("!! cannot read %s from %s" % (nm, src))
            bad += 1
    if bad:
        return 1

    lo, hi = ijbit
    bit = 1 << lo
    if clip1 != (clip0 | bit) or (clip1 & ~bit) != clip0:
        print("!! clip 0x%08x -> 0x%08x is not `| (1 << %d)` (XML pos %d)"
              % (clip0, clip1, lo, lo))
        bad += 1
    else:
        print("ok clip  0x%08x -> 0x%08x: bit %d added (IJ_PERSP_CENTER, "
              "a3xx.xml GRAS_CL_CLIP_CNTL), no other bit moved"
              % (clip0, clip1, lo))

    rlo, rhi = ijreg
    mask = ((1 << (rhi - rlo + 1)) - 1) << rlo
    want = regid(1, 0) << rlo
    if (h3b & mask) != want:
        print("!! hlsq3 0x%08x has IJPERSPCENTERREGID = %d, want regid(1,0) = "
              "%d (bits %d:%d)" % (h3b, (h3b & mask) >> rlo, regid(1, 0),
                                   rlo, rhi))
        bad += 1
    elif (h3b & ~mask) != (h3 & ~mask):
        print("!! hlsq3 0x%08x changed bits outside bits %d:%d (was 0x%08x)"
              % (h3b, rlo, rhi, h3))
        bad += 1
    else:
        print("ok hlsq3 0x%08x -> 0x%08x: IJPERSPCENTERREGID = %d (regid(1,0) "
              "= r1.x, a3xx.xml HLSQ_CONTROL_3_REG bits %d:%d); the other "
              "three fields stay %d = none"
              % (h3, h3b, regid(1, 0), rlo, rhi, (h3 >> 8) & 0xff))

    b = BUILDS.get("b681", {})
    if b.get("clip") != clip1 or b.get("hlsq3") != h3b:
        print("!! BUILDS['b681'] does not carry the driver's values")
        bad += 1
    else:
        print("ok BUILDS['b681'] clip/hlsq3 equal the driver's literals")

    # b682 -- one variable against b681: the clip bit kept, the regid
    # reverted to A306_HLSQ3 (0x3f3f3f3f, every IJ destination = none).
    if clip2 != clip1:
        print("!! b682 clip 0x%08x is not b681's 0x%08x: the enable moved"
              % (clip2, clip1))
        bad += 1
    elif h3c != h3:
        print("!! b682 hlsq3 0x%08x is not A306_HLSQ3 0x%08x: the regid "
              "was not reverted" % (h3c, h3))
        bad += 1
    else:
        print("ok b682 clip 0x%08x = b681's (IJ_PERSP_CENTER kept), hlsq3 "
              "0x%08x = A306_HLSQ3 (regid reverted) -- one variable"
              % (clip2, h3c))
    b2 = BUILDS.get("b682", {})
    if b2.get("clip") != clip2 or b2.get("hlsq3") != h3c:
        print("!! BUILDS['b682'] does not carry the driver's values")
        bad += 1
    else:
        print("ok BUILDS['b682'] clip/hlsq3 equal the driver's literals")

    # b683 -- b676's transform clip (0x018b0000) | IJ_PERSP_CENTER, and b681's
    # hlsq3 regid r1.x.
    clip3 = define("A306_D4_CLIP_COORD_B683")
    h3d = define("A306_HLSQ3_B683")
    clip676 = define("A306_D4_CLIP_COORD_B676")
    if clip3 is None or h3d is None or clip676 is None:
        print("!! cannot read the b683 / b676 defines from %s" % src)
        bad += 1
    else:
        if clip3 != (clip676 | bit):
            print("!! b683 clip 0x%08x is not b676's 0x%08x | bit %d"
                  % (clip3, clip676, lo))
            bad += 1
        elif h3d != h3b:
            print("!! b683 hlsq3 0x%08x is not b681's 0x%08x" % (h3d, h3b))
            bad += 1
        else:
            print("ok b683 clip 0x%08x = b676's transform clip | IJ_PERSP_"
                  "CENTER, hlsq3 0x%08x = b681's regid r1.x" % (clip3, h3d))
    b3 = BUILDS.get("b683", {})
    if b3.get("clip") != clip3 or b3.get("hlsq3") != h3d:
        print("!! BUILDS['b683'] does not carry the driver's values")
        bad += 1
    else:
        print("ok BUILDS['b683'] clip/hlsq3 equal the driver's literals")

    # b684 -- THE FRAGMENT COORDINATE'S DESTINATION. Three literals, each
    # re-derived from a3xx.xml:
    #   HLSQ_CONTROL_1.FRAGCOORDXYREGID  regid(0,0) -> regid(1,0) = 4 (r1.x),
    #                                    ZW and every other bit unchanged;
    #   GRAS_CL_CLIP_CNTL                b676's clip with ALL FOUR IJ bits clear;
    #   HLSQ_CONTROL_3_REG               A306_HLSQ3 (all four destinations 63).
    xyf = field("HLSQ_CONTROL_1_REG", "FRAGCOORDXYREGID")
    zwf = field("HLSQ_CONTROL_1_REG", "FRAGCOORDZWREGID")
    ijmask = 0
    ijok = True
    for nm in ("IJ_PERSP_CENTER", "IJ_NON_PERSP_CENTER",
               "IJ_PERSP_CENTROID", "IJ_NON_PERSP_CENTROID"):
        f = field("GRAS_CL_CLIP_CNTL", nm)
        if f is None:
            ijok = False
            break
        ijmask |= 1 << f[0]
    h1 = define("A306_HLSQ1")
    h1b = define("A306_HLSQ1_B684")
    clip4 = define("A306_D4_CLIP_COORD_B684")
    h3e = define("A306_HLSQ3_B684")
    if (xyf is None or zwf is None or not ijok or h1 is None or
            h1b is None or clip4 is None or h3e is None):
        print("!! cannot read the b684 defines / HLSQ_CONTROL_1 fields "
              "from the driver or a3xx.xml")
        bad += 1
    else:
        def fld(v, f):
            lo, hi = f
            return (v >> lo) & ((1 << (hi - lo + 1)) - 1)
        xmask = ((1 << (xyf[1] - xyf[0] + 1)) - 1) << xyf[0]
        zmask = ((1 << (zwf[1] - zwf[0] + 1)) - 1) << zwf[0]
        if fld(h1, xyf) != regid(0, 0):
            print("!! A306_HLSQ1 FRAGCOORDXYREGID is %d, not regid(0,0) = 0"
                  % fld(h1, xyf))
            bad += 1
        elif fld(h1b, xyf) != regid(1, 0):
            print("!! A306_HLSQ1_B684 FRAGCOORDXYREGID is %d, not regid(1,0) "
                  "= %d (r1.x)" % (fld(h1b, xyf), regid(1, 0)))
            bad += 1
        elif fld(h1b, zwf) != fld(h1, zwf):
            print("!! A306_HLSQ1_B684 FRAGCOORDZWREGID %d != A306_HLSQ1's %d: "
                  "ZW moved with XY" % (fld(h1b, zwf), fld(h1, zwf)))
            bad += 1
        elif (h1b & ~(xmask | zmask)) != (h1 & ~(xmask | zmask)):
            print("!! A306_HLSQ1_B684 0x%08x changed bits outside the two "
                  "FRAGCOORD fields (was 0x%08x)" % (h1b, h1))
            bad += 1
        else:
            print("ok hlsq1  0x%08x -> 0x%08x: FRAGCOORDXYREGID %d -> %d "
                  "(regid(1,0) = r1.x, a3xx.xml HLSQ_CONTROL_1_REG bits "
                  "%d:%d); ZW stays %d and no other bit moved"
                  % (h1, h1b, fld(h1, xyf), fld(h1b, xyf), xyf[0], xyf[1],
                     fld(h1b, zwf)))
        if clip4 != clip676 or (clip4 & ijmask) != 0:
            print("!! b684 clip 0x%08x is not b676's 0x%08x with all IJ bits "
                  "(mask 0x%x) clear" % (clip4, clip676, ijmask))
            bad += 1
        elif h3e != h3:
            print("!! b684 hlsq3 0x%08x is not A306_HLSQ3 0x%08x" % (h3e, h3))
            bad += 1
        else:
            print("ok b684 clip 0x%08x = b676's transform clip, IJ bits "
                  "(mask 0x%x) clear; hlsq3 0x%08x = A306_HLSQ3 (no IJ "
                  "destination)" % (clip4, ijmask, h3e))
    b4 = BUILDS.get("b684", {})
    if (b4.get("clip") != clip4 or b4.get("hlsq3") != h3e or
            b4.get("hlsq1") != h1b):
        print("!! BUILDS['b684'] does not carry the driver's values")
        bad += 1
    else:
        print("ok BUILDS['b684'] clip/hlsq3/hlsq1 equal the driver's literals")

    # b685 -- b684's hlsq1 (XY 4 -> r1.x) + b681's IJ pair (clip bit 12 and
    # hlsq3 = regid r1.x).
    clip5 = define("A306_D4_CLIP_COORD_B685")
    h3f = define("A306_HLSQ3_B685")
    if clip5 is None or h3f is None:
        print("!! cannot read the b685 defines from %s" % src)
        bad += 1
    elif clip4 is None or h3e is None or clip5 != (clip4 | bit):
        print("!! b685 clip 0x%08x is not b684's clip 0x%08x | bit %d"
              % (clip5 or 0, clip4 or 0, lo))
        bad += 1
    elif h3f != h3b:
        print("!! b685 hlsq3 0x%08x is not b681's 0x%08x" % (h3f, h3b))
        bad += 1
    else:
        print("ok b685 clip 0x%08x = b684's clip | IJ_PERSP_CENTER, "
              "hlsq3 0x%08x = b681's regid r1.x" % (clip5, h3f))
    b5 = BUILDS.get("b685", {})
    if (b5.get("clip") != clip5 or b5.get("hlsq3") != h3f or
            b5.get("hlsq1") != h1b):
        print("!! BUILDS['b685'] does not carry the driver's values")
        bad += 1
    else:
        print("ok BUILDS['b685'] clip/hlsq3/hlsq1 equal the driver's literals")

    # b695 -- b684's stream entry for entry: same clip, same hlsq3, same hlsq1.
    # The one variable (the register footprint) is checked by verify-fp.
    b6 = BUILDS.get("b695", {})
    if (b6.get("clip") != clip4 or b6.get("hlsq3") != h3e or
            b6.get("hlsq1") != h1b):
        print("!! BUILDS['b695'] does not carry b684's clip/hlsq3/hlsq1")
        bad += 1
    else:
        print("ok BUILDS['b695'] clip/hlsq3/hlsq1 equal b684's (one variable: "
              "the footprint)")
    # b696 -- b695's stream entry for entry; the ONE variable is fo11 -> fo14
    # in the cycle's fourth slot (docs/11 7.264).  A drift in clip/hlsq1/
    # hlsq3/fp would make the witness check compare against the wrong image.
    b7 = BUILDS.get("b696", {})
    if (b7.get("clip") != b6.get("clip") or b7.get("hlsq3") != b6.get("hlsq3") or
            b7.get("hlsq1") != b6.get("hlsq1") or b7.get("fsfp") != b6.get("fsfp") or
            b7.get("vsfp") != b6.get("vsfp")):
        print("!! BUILDS['b696'] does not carry b695's clip/hlsq3/hlsq1/fp")
        bad += 1
    else:
        print("ok BUILDS['b696'] clip/hlsq3/hlsq1/fp equal b695's (one "
              "variable: fo11 -> fo14)")
    cyc7 = b7.get("cycle") or []
    if (len(cyc7) != 4 or cyc7[3] != b7.get("disc") or "fo14" not in cyc7 or
            "fo11" in cyc7):
        print("!! BUILDS['b696'] cycle %s is not fo6/fo7/fo8/fo14 with disc "
              "fo14" % " ".join(cyc7))
        bad += 1
    else:
        print("ok BUILDS['b696'] cycle %s ends in its disc program fo14"
              % " ".join(cyc7))
    # b697 -- b696's stream entry for entry (same clip/hlsq3/hlsq1/fp); the
    # cycle carries two probes against same-height references: fo15 (B from
    # an immediate) at the 512 slot and fo16 (fo7's reads, draw swap 3) at
    # the 256 slot.
    b8 = BUILDS.get("b697", {})
    if (b8.get("clip") != b7.get("clip") or b8.get("hlsq3") != b7.get("hlsq3") or
            b8.get("hlsq1") != b7.get("hlsq1") or b8.get("fsfp") != b7.get("fsfp") or
            b8.get("vsfp") != b7.get("vsfp")):
        print("!! BUILDS['b697'] does not carry b696's clip/hlsq3/hlsq1/fp")
        bad += 1
    else:
        print("ok BUILDS['b697'] clip/hlsq3/hlsq1/fp equal b696's (one "
              "variable per probe: the B instruction / the draw's swap)")
    cyc8 = b8.get("cycle") or []
    p15 = PROGS[[p["name"] for p in PROGS].index("fo15")] \
        if any(p["name"] == "fo15" for p in PROGS) else {}
    p16 = PROGS[[p["name"] for p in PROGS].index("fo16")] \
        if any(p["name"] == "fo16" for p in PROGS) else {}
    if (cyc8 != ["fo6", "fo7", "fo15", "fo16"] or
            p15.get("const_b") != 0.5 or p15.get("reads") != [None, (2, 0), (3, 0)] or
            p16.get("swap") != 3 or p16.get("reads") != [(4, 0), (5, 0), (6, 0)]):
        print("!! BUILDS['b697'] cycle %s / fo15 %r / fo16 %r is not "
              "fo6/fo7/fo15(const B 0.5)/fo16(fo7 reads, swap 3)"
              % (" ".join(cyc8), p15.get("const_b"), p16.get("swap")))
        bad += 1
    else:
        print("ok BUILDS['b697'] cycle %s -- fo15 const_b %g, fo16 swap %d"
              % (" ".join(cyc8), p15["const_b"], p16["swap"]))
    # b698 -- b697's stream entry for entry; the ONE device variable is the
    # constant-B probe's constant: fo15 (0.5 -> 0x80, equal to the 0x80
    # reference state) becomes fo17 (0.75 -> 0xbf, equal to neither reference
    # state and neither rail).  The reference criterion is relative now; that
    # is harness, not device.
    b9 = BUILDS.get("b698", {})
    if (b9.get("clip") != b8.get("clip") or b9.get("hlsq3") != b8.get("hlsq3") or
            b9.get("hlsq1") != b8.get("hlsq1") or b9.get("fsfp") != b8.get("fsfp") or
            b9.get("vsfp") != b8.get("vsfp")):
        print("!! BUILDS['b698'] does not carry b697's clip/hlsq3/hlsq1/fp")
        bad += 1
    else:
        print("ok BUILDS['b698'] clip/hlsq3/hlsq1/fp equal b697's (one "
              "variable: fo15's immediate 0.5 -> fo17's 0.75)")
    cyc9 = b9.get("cycle") or []
    p17 = PROGS[[p["name"] for p in PROGS].index("fo17")] \
        if any(p["name"] == "fo17" for p in PROGS) else {}
    if (cyc9 != ["fo6", "fo7", "fo17", "fo16"] or
            p17.get("const_b") != 0.75 or p17.get("reads") != [None, (2, 0), (3, 0)] or
            p17.get("marker") != 0xF0 or p16.get("swap") != 3):
        print("!! BUILDS['b698'] cycle %s / fo17 %r is not "
              "fo6/fo7/fo17(const B 0.75, marker 0xf0)/fo16(fo7 reads, swap 3)"
              % (" ".join(cyc9), p17.get("const_b")))
        bad += 1
    else:
        print("ok BUILDS['b698'] cycle %s -- fo17 const_b %g (0x%02x), fo16 swap %d"
              % (" ".join(cyc9), p17["const_b"],
                 int(round(p17["const_b"] * 255.0)), p16["swap"]))
    # b699 -- b698's stream with the constant-B probe's constant moved again:
    # fo17 (0.75 -> 0xbf) becomes fo18 (0.6 -> 0x99).
    ba = BUILDS.get("b699", {})
    if (ba.get("clip") != b9.get("clip") or ba.get("hlsq3") != b9.get("hlsq3") or
            ba.get("hlsq1") != b9.get("hlsq1") or ba.get("fsfp") != b9.get("fsfp") or
            ba.get("vsfp") != b9.get("vsfp")):
        print("!! BUILDS['b699'] does not carry b698's clip/hlsq3/hlsq1/fp")
        bad += 1
    else:
        print("ok BUILDS['b699'] clip/hlsq3/hlsq1/fp equal b698's (one "
              "variable: fo17's constant 0.75 -> fo18's 0.6)")
    cyca = ba.get("cycle") or []
    p18 = PROGS[[p["name"] for p in PROGS].index("fo18")] \
        if any(p["name"] == "fo18" for p in PROGS) else {}
    if (cyca != ["fo6", "fo7", "fo18", "fo16"] or
            p18.get("const_b") != 0.6 or p18.get("reads") != [None, (2, 0), (3, 0)] or
            p18.get("marker") != 0x50 or p16.get("swap") != 3):
        print("!! BUILDS['b699'] cycle %s / fo18 %r is not "
              "fo6/fo7/fo18(const B 0.6, marker 0x50)/fo16(fo7 reads, swap 3)"
              % (" ".join(cyca), p18.get("const_b")))
        bad += 1
    else:
        print("ok BUILDS['b699'] cycle %s -- fo18 const_b %g (0x%02x), fo16 swap %d"
              % (" ".join(cyca), p18["const_b"],
                 int(round(p18["const_b"] * 255.0)), p16["swap"]))
    # b700 -- b699's stream with the fourth slot's program replaced: fo16
    # (swap probe) becomes fo19 (the constant reset, B,G,R <- c0.x, marker
    # 0x78, no immediate).  The other three slots and the stream constants
    # are unchanged.
    bb = BUILDS.get("b700", {})
    if (bb.get("clip") != ba.get("clip") or bb.get("hlsq3") != ba.get("hlsq3") or
            bb.get("hlsq1") != ba.get("hlsq1") or bb.get("fsfp") != ba.get("fsfp") or
            bb.get("vsfp") != ba.get("vsfp")):
        print("!! BUILDS['b700'] does not carry b699's clip/hlsq3/hlsq1/fp")
        bad += 1
    else:
        print("ok BUILDS['b700'] clip/hlsq3/hlsq1/fp equal b699's (one "
              "variable: fo16's slot -> fo19, the constant reset)")
    cycb = bb.get("cycle") or []
    p19 = PROGS[[p["name"] for p in PROGS].index("fo19")] \
        if any(p["name"] == "fo19" for p in PROGS) else {}
    if (cycb != ["fo6", "fo7", "fo18", "fo19"] or
            p19.get("const_c") != 0 or p19.get("reads") != [None, None, None] or
            p19.get("marker") != 0x78 or "const_b" in p19):
        print("!! BUILDS['b700'] cycle %s / fo19 %r is not "
              "fo6/fo7/fo18/fo19(const c0.x, marker 0x78, no immediate)"
              % (" ".join(cycb), p19.get("const_c")))
        bad += 1
    else:
        print("ok BUILDS['b700'] cycle %s -- fo19 const_c c%d.x (marker 0x%02x, "
              "no immediate)" % (" ".join(cycb), p19["const_c"], p19["marker"]))
    return 1 if bad else 0


def verify_fp(src="xnu/iokit/Kernel/arm/OP2GPU8916.cpp"):
    """b695 -- the register footprint macros and every ctrl0 site.

    Reads A306_VS_FULLFOOTPRINT / A306_FS_FULLFOOTPRINT out of the driver,
    checks them against BUILDS['b695'] (vsfp 2, fsfp 4 -- fd3's
    FULLREGFOOTPRINT(max_reg + 1): the VS reads r0..r1, fo6/fo11 r0..r3),
    and checks that the old literal `(1U << 10)` is no longer a ctrl0
    footprint anywhere: every SP_VS/FS_CTRL_REG0 construction uses one of
    the two macros. HALFREGFOOTPRINT (bits 4:9) stays 1 at every site.
    """
    bad = 0
    try:
        s = open(src).read()
    except OSError as exc:
        print("!! cannot read %s: %s" % (src, exc))
        return 2

    def define(name):
        m = re.search(r"^#define\s+%s\s+(.+?)\s*$" % re.escape(name), s, re.M)
        if not m:
            return None
        try:
            return int(eval(m.group(1).replace("U", ""), {"__builtins__": {}}))
        except Exception:
            return None

    vsfp = define("A306_VS_FULLFOOTPRINT")
    fsfp = define("A306_FS_FULLFOOTPRINT")
    b = BUILDS.get("b695", {})
    if vsfp is None or fsfp is None:
        print("!! cannot read the footprint macros from %s" % src)
        return 1
    if b.get("vsfp") != vsfp or b.get("fsfp") != fsfp:
        print("!! BUILDS['b695'] vsfp/fsfp %s/%s != driver %s/%s"
              % (b.get("vsfp"), b.get("fsfp"), vsfp, fsfp))
        bad += 1
    else:
        print("ok BUILDS['b695'] vsfp %d fsfp %d equal the driver's macros"
              % (vsfp, fsfp))
    if vsfp != 2 or fsfp != 4:
        print("!! footprint values %d/%d are not fd3's 2/4 (VS reads r1, "
              "fo6/fo11 read r0..r3)" % (vsfp, fsfp))
        bad += 1
    nvs = s.count("(A306_VS_FULLFOOTPRINT << 10)")
    nfs = s.count("(A306_FS_FULLFOOTPRINT << 10)")
    if nvs < 3 or nfs < 3:
        print("!! only %d VS and %d FS ctrl0 sites use the footprint macros "
              "(want >= 3 each)" % (nvs, nfs))
        bad += 1
    else:
        print("ok %d VS and %d FS ctrl0 sites carry the footprint macros"
              % (nvs, nfs))
    # the old literal `(1U << 10)` must not survive inside any ctrl0 word:
    # the only legal uses in the file are unrelated flags (bit 10 elsewhere).
    stale = [i + 1 for i, ln in enumerate(s.splitlines())
             if "(1U << 10)" in ln and "FOOTPRINT" not in ln
             and "OP2_GPU_FLAG_DRAW" not in ln
             and "A306_RB_MSAA_ONCE" not in ln]
    if stale:
        print("!! stale `(1U << 10)` at lines %s" % stale)
        bad += 1
    else:
        print("ok no stale FULLREGFOOTPRINT=1 literal remains")
    return 1 if bad else 0


def verify_samtex(src="xnu/iokit/Kernel/arm/OP2GPU8916.cpp"):
    """b686 -- the sampler program's words, checked against the driver.

    Reads `static const uint32_t kIr3SamTex[10]` out of the driver source and
    compares it with BUILDS['b686']['samtex'] -- the same shape `check()` uses
    for the scan programs. The b686 witness prints the first two dwords, so
    this is what makes those two dwords a statement about the image.
    """
    bad = 0
    try:
        s = open(src).read()
    except OSError as exc:
        print("!! cannot read %s: %s" % (src, exc))
        return 2
    at = s.find("static const uint32_t kIr3SamTex[")
    if at < 0:
        print("!! no `static const uint32_t kIr3SamTex[` in %s" % src)
        return 2
    body = s[at:s.find("};", at)]
    got = []
    for tok in body.replace(",", " ").split():
        if tok.startswith("0x") and tok.endswith("U"):
            got.append(int(tok[:-1], 16))
    want = BUILDS.get("b686", {}).get("samtex")
    if want is None:
        print("!! BUILDS['b686'] carries no samtex table")
        return 1
    if got != want:
        print("!! kIr3SamTex MISMATCH")
        for i in range(max(len(got), len(want))):
            g = got[i] if i < len(got) else None
            w = want[i] if i < len(want) else None
            if g != w:
                print("     dword %2d: source %s  table %s" % (
                    i, "0x%08x" % g if g is not None else "-",
                    "0x%08x" % w if w is not None else "-"))
        bad += 1
    else:
        print("ok kIr3SamTex 10 dwords equal BUILDS['b686']['samtex']; "
              "witness op 0x%08x 0x%08x" % (want[0], want[1]))
    return 1 if bad else 0


def verify_copyconst(src="xnu/iokit/Kernel/arm/OP2GPU8916.cpp"):
    """b691 -- the echo program's words, checked against the driver.

    Reads `static const uint32_t kIr3CopyConst[10]` out of the driver source
    and compares it with BUILDS['b691']['copyconst'] -- the same shape
    `verify_samtex` uses for the sampler. The b691 witness prints the first
    two dwords, so this is what makes those two dwords a statement about
    the image.
    """
    bad = 0
    try:
        s = open(src).read()
    except OSError as exc:
        print("!! cannot read %s: %s" % (src, exc))
        return 2
    at = s.find("static const uint32_t kIr3CopyConst[")
    if at < 0:
        print("!! no `static const uint32_t kIr3CopyConst[` in %s" % src)
        return 2
    body = s[at:s.find("};", at)]
    got = []
    for tok in body.replace(",", " ").split():
        if tok.startswith("0x") and tok.endswith("U"):
            got.append(int(tok[:-1], 16))
    want = BUILDS.get("b691", {}).get("copyconst")
    if want is None:
        print("!! BUILDS['b691'] carries no copyconst table")
        return 1
    if got != want:
        print("!! kIr3CopyConst MISMATCH")
        for i in range(max(len(got), len(want))):
            g = got[i] if i < len(got) else None
            w = want[i] if i < len(want) else None
            if g != w:
                print("     dword %2d: source %s  table %s" % (
                    i, "0x%08x" % g if g is not None else "-",
                    "0x%08x" % w if w is not None else "-"))
        bad += 1
    else:
        print("ok kIr3CopyConst 10 dwords equal BUILDS['b691']['copyconst']; "
              "witness op 0x%08x 0x%08x" % (want[0], want[1]))
    return 1 if bad else 0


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
                "fo8": "kIr3Scan789", "fo11": "kIr3Disc",
                "fo12": "kIr3Cat1", "fo14": "kIr3DiscOrder",
                "fo15": "kIr3ConstB", "fo16": "kIr3ColorSwap",
                "fo17": "kIr3ConstB75", "fo18": "kIr3ConstB60",
                "fo19": "kIr3ConstC", "fo20": "kIr3ConstD",
                "fo21": "kIr3Ref21"}[p["name"]]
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
        print("ok %-12s %-14s 10 dwords match the rules (cat %d)" % (
            p["name"], name, p.get("cat", 2)))
    # markers must be unique: attribution is by marker byte
    seen = {}
    for p in PROGS:
        if p["marker"] in seen:
            print("!! marker 0x%02x used by both %s and %s" %
                  (p["marker"], seen[p["marker"]], p["name"]))
            bad += 1
        seen[p["marker"]] = p["name"]

    # EVERY PROGRAM'S MARKER MUST ALSO BE REGISTERED FOR THE HISTOGRAM GATE.
    #
    # b679 lost two of its three discriminator measurements to exactly this:
    # fo12 was added to kOp2FsProgs with marker 0xb0 and kOp2DiagMarkers was not
    # updated, so the gate (draw ordinal < 10, client quad, or a registered
    # marker) never let fo12's box through after the first ten draws. From the
    # log that is indistinguishable from a measurement that was taken and lost,
    # which is why it is checked here rather than noticed later.
    #
    # The two tables are one fact in two places, and a fact in two places is
    # wrong in one of them eventually.
    at = src.find("static const uint32_t kOp2DiagMarkers[]")
    if at < 0:
        print("!! no `static const uint32_t kOp2DiagMarkers[]` -- the histogram "
              "gate cannot be held to the program table")
        bad += 1
    else:
        body = src[at:src.find("};", at)]
        reg = set()
        for tok in body.replace(",", " ").split():
            if tok.startswith("0x") and tok.endswith("U"):
                reg.add(int(tok[:-1], 16))
        miss = [(p["name"], p["marker"]) for p in PROGS
                if p["marker"] not in reg]
        for name, mark in miss:
            print("!! %-12s marker 0x%02x is NOT in kOp2DiagMarkers -- its box "
                  "stops being histogrammed after the first ten draws, and the "
                  "capture reads as a missing measurement rather than an "
                  "unregistered marker" % (name, mark))
            bad += 1
        if not miss:
            print("ok %-12s %d of %d program markers are registered for the "
                  "histogram gate" % ("markers", len(PROGS), len(PROGS)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
