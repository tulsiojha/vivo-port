#!/bin/sh
#
# b673 verdict -- WHICH REGISTER HOLDS THE FRAGMENT COORDINATE?
#
# THE INSTRUMENT. kIr3RegScan (fo5) reads r1.x, r2.x and r3.x and writes them
# STRAIGHT to the colour, scaled by c0.x = 1/1242, with r0.w = 1.0 as the last
# instruction. There is no sampler and no texel floor between the register file
# and the readback. The channel map is measured (b542/b598): r0.x -> B,
# r0.y -> G, r0.z -> R, r0.w -> A. So:
#
#   B byte = r1.x / 1242      G byte = r2.x / 1242
#   R byte = r3.x / 1242      A byte = 0xff  (program identity)
#
# THE DWORDS, PRE-REGISTERED. The byte that is nonzero names the register:
#
#   0xff000000   r1.x = r2.x = r3.x = 0 -- the coordinate is in NONE of them
#   0xff0000xx   r1.x live (B)         0xff00xx00  r2.x live (G)
#   0xffxx0000   r3.x live (R)         0xff000034  that register is 1.0 exactly
#
# and a byte that SWEEPS across the box is the fragment coordinate, because
# 1/1242 maps x in 0..1242 onto a full 0..0xff byte.
#
# WHAT THIS BOOT DOES NOT CLAIM. It probes .x of r1, r2, r3 only. r0 was
# measured at ~1.0 by b639 and is not re-probed: one boot, one question. A
# negative here does not say the coordinate does not exist -- it says it is not
# in the probed registers, which with b639's r0 puts it nowhere in the GPR file
# and redirects the search to COORD_MASK and the rasteriser.
#
# ORDER OF REFUSALS: image, capture, instrument, precondition, measurement.
# A refusal is a statement about this harness or this boot, never about the GPU.

TAG="${1:-b673}"
L="out/${TAG}-cycle.log"

if [ ! -f "$L" ]; then
	echo "VERDICT: no_log -- $L does not exist"
	exit 1
fi

# 1. THE IMAGE MUST IDENTIFY ITSELF. b672's capture runs fo1 and its band dwords
#    are 0xff8000xx; this boot runs fo5 and its band dwords are 0xff0000xx. A
#    capture with neither marker must not be read as either.
if ! grep -aq 'b673 REGSCAN' "$L"; then
	echo "VERDICT: wrong_image -- no 'b673 REGSCAN' marker, so this is not the b673 kernel and no dword here is a register reading"
	exit 1
fi

# 2. THE CAPTURE MUST BE CLOSED. The marker goes to the runner's STDOUT, never
#    into the ring -- checking only $L refused a good 931,165 B boot on b672.
MARK=$( { grep -a '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null
          grep -a '=== captured ' "$L" 2>/dev/null
          grep -a '=== captured ' "out/${TAG}-run.log" 2>/dev/null; } | tail -1)
if [ -z "$MARK" ]; then
	echo "VERDICT: no_capture -- no '=== captured' in the ring, the cycle log or the run log, so nothing here is a measurement"
	exit 1
fi

# 3. THE BAND MUST HAVE RUN WITH THIS PROGRAM. The b673 BAND line names the
#    selected entry and prints its three SRC1 dwords, so a page holding another
#    program cannot pass as this one.
BAND=$(grep -ac 'b673 BAND .*src1 0x10100004 0x10100008 0x1010000c' "$L")
BAND=${BAND:-0}
if [ "$BAND" -lt 1 ]; then
	echo "VERDICT: no_band -- 0 band draws reported fo5's own three SRC1 dwords (0x10100004 0x10100008 0x1010000c); either the band did not run or the page holds a different program"
	exit 1
fi

# 4. A DRAW THAT DID NOT RETIRE PROVED NOTHING (b666: ok is the call's return
#    value, the fences are the pipe's answer).
RET=$(grep -a 'control:' "$L" | grep -ac 'fences 4/4')
RET=${RET:-0}
if [ "$RET" -eq 0 ]; then
	echo "VERDICT: no_retire -- 0 control draws reported 'fences 4/4'; no dword from this boot is a measurement"
	exit 1
fi

# 5. THE PRECONDITION. A uniform reading is evidence only if the readback box is
#    wider than one dword. Every histogram prints its changed-dword count, so a
#    1-dword box is visible and must be refused rather than interpreted.
WIDEST=$(grep -ao 'histogram: [0-9]* distinct in [0-9]* changed' "$L" \
    | sed 's/.* in \([0-9]*\) changed/\1/' | sort -n | tail -1)
WIDEST=${WIDEST:-0}
# `-eq 1`, NOT `-le 1`. A log with NO histograms at all also reports 0 here, and
# `-le 1` classified that as a too-small box -- a statement about a readback that
# never happened. Absent and one-dword are different faults and the coverage set
# caught this one before any flash.
if [ "$WIDEST" -eq 1 ]; then
	echo "VERDICT: box_too_small -- the widest histogram covers $WIDEST changed dword; a 1-dword box makes every program look uniform, so this boot cannot separate a constant register from a varying one"
	exit 1
fi

# 6. THE MEASUREMENT. Classify every histogram's leading dword. The families are
#    disjoint by construction, so the count of each is the answer.
SEEN=$(grep -ao 'histogram: .*-- 0x[0-9a-f]\{8\} x[0-9]*' "$L" \
    | sed 's/.*-- //' | sort | uniq -c | sort -rn | head -8 \
    | tr '\n' ' ' | sed 's/  */ /g')

# A dword belongs to this program iff its A byte is 0xff and it is not one of
# the other table's outputs. fo0 0xffffffff, fo2 0x40404040 and fo3 0xffbf8040
# are excluded by value; page C (fo1/fo4) is excluded by R = 0x80 with the low
# half below 0x400, which is the texel encoding 0xff800yyxx.
TOT=0; ZERO=0; R1=0; R2=0; R3=0; MULTI=0; FOREIGN=0; AMBIG=0
for dw in $(grep -ao 'histogram: .*-- 0x[0-9a-f]\{8\}' "$L" \
            | sed 's/.*-- 0x//'); do
	TOT=$((TOT + 1))
	[ "$dw" = "ffffffff" ] && { FOREIGN=$((FOREIGN + 1)); continue; }
	[ "$dw" = "40404040" ] && { FOREIGN=$((FOREIGN + 1)); continue; }
	[ "$dw" = "ffbf8040" ] && { FOREIGN=$((FOREIGN + 1)); continue; }
	a=$(( 0x$dw >> 24 & 0xff ))
	r=$(( 0x$dw >> 16 & 0xff ))
	g=$(( 0x$dw >>  8 & 0xff ))
	b=$(( 0x$dw       & 0xff ))
	if [ "$a" -ne 255 ]; then FOREIGN=$((FOREIGN + 1)); continue; fi
	#
	# 0xff800000 IS AMBIGUOUS AND MUST NOT BE CLASSIFIED. It is page C's texel
	# (0,0) AND it is this program's output when r3.x is 621..626, because
	# R = r3.x/1242 and 0x80/255 * 1242 = 623. R = 0x80 is also exactly
	# A306_TEX_C_MARK, which is the collision the b673 design did not foresee.
	#
	# The first version of this harness swept it into FOREIGN and reported
	# `program_not_run` -- a criterion firing on the normal path, which is the
	# defect RULES.md names. It is counted separately and the verdict refuses.
	#
	if [ "$dw" = "ff800000" ]; then AMBIG=$((AMBIG + 1)); continue; fi
	# page C texel: R = 0x80 and the dword is 0xff8000..0xff8003ff
	if [ "$r" -eq 128 ] && [ $((0x$dw)) -le $((0xff8003ff)) ] && \
	   [ $((0x$dw)) -ge $((0xff800000)) ]; then
		FOREIGN=$((FOREIGN + 1)); continue
	fi
	n=0
	[ "$r" -ne 0 ] && n=$((n + 1))
	[ "$g" -ne 0 ] && n=$((n + 1))
	[ "$b" -ne 0 ] && n=$((n + 1))
	if [ "$n" -eq 0 ]; then ZERO=$((ZERO + 1))
	elif [ "$n" -gt 1 ]; then MULTI=$((MULTI + 1))
	elif [ "$b" -ne 0 ]; then R1=$((R1 + 1))
	elif [ "$g" -ne 0 ]; then R2=$((R2 + 1))
	else R3=$((R3 + 1))
	fi
done

if [ "$TOT" -eq 0 ]; then
	echo "VERDICT: no_histogram -- the band drew $BAND time(s) and no histogram was printed, so no register was read"
	exit 1
fi

if [ $((ZERO + R1 + R2 + R3 + MULTI)) -eq 0 ]; then
	if [ "$AMBIG" -gt 0 ]; then
		echo "VERDICT: ambiguous_marker -- $AMBIG histogram(s) read exactly 0xff800000, which is BOTH page C's texel (0,0) AND this program's output when r3.x is 621..626 (R = r3.x/1242, and 0x80/255*1242 = 623); R = 0x80 is also A306_TEX_C_MARK, so this boot CANNOT separate 'r3.x is live and constant' from 'a sampler still fetched page C', and the instrument must be changed rather than the answer guessed"
		echo "  observed: $SEEN"
		exit 0
	fi
	echo "VERDICT: program_not_run -- $TOT histograms and not one carried A 0xff from this program (they are fo0/fo2/fo3/page C dwords); the page or the bind is wrong, so this is not a register reading"
	echo "  observed: $SEEN"
	exit 1
fi

# 7. THE VERDICT. A single live register whose byte is CONSTANT is a default
#    value; the same register sweeping is the coordinate. The histogram's own
#    distinct count is the discriminator, and it is printed beside the dword.
#
#    THE SED MUST STRIP THE LABEL TOO. `sed 's/ distinct//'` leaves
#    "histogram: 13", and `[ "histogram: 13" -gt 1 ]` is a non-numeric test that
#    fails silently -- so a 13-distinct ramp reported as `r1_constant`. The
#    coverage set caught it; a real boot would have hidden it behind a plausible
#    answer, which is the worst kind.
RAMP=$(grep -ao 'histogram: [0-9]* distinct' "$L" \
    | sed 's/histogram: //; s/ distinct//' | sort -n | tail -1)
RAMP=${RAMP:-0}

if [ "$MULTI" -gt 0 ]; then
	echo "VERDICT: multi_register -- $MULTI histogram(s) carried two or more live bytes, so more than one probed register holds a value; read the byte pattern in 'observed' before drawing any conclusion"
	echo "  observed: $SEEN"
	exit 0
fi

if [ "$R1" -gt 0 ]; then
	if [ "${RAMP:-0}" -gt 1 ]; then
		echo "VERDICT: r1_ramp -- r1.x is live and VARIES across the box (B byte, up to $RAMP distinct dwords); the fragment coordinate is in r1, FRAGCOORDXYREGID is not honoured as r0, and the fix is a one-field change to the register id -- WALLPAPER UNBLOCKED"
	else
		echo "VERDICT: r1_constant -- r1.x is live but the box is uniform, so it is a default-filled register and not the coordinate"
	fi
	echo "  observed: $SEEN"
	exit 0
fi

if [ "$R2" -gt 0 ]; then
	if [ "${RAMP:-0}" -gt 1 ]; then
		echo "VERDICT: r2_ramp -- r2.x is live and VARIES across the box (G byte, up to $RAMP distinct dwords); the fragment coordinate is in r2 -- WALLPAPER UNBLOCKED once the program reads it"
	else
		echo "VERDICT: r2_constant -- r2.x is live but the box is uniform, so it is a default-filled register and not the coordinate"
	fi
	echo "  observed: $SEEN"
	exit 0
fi

if [ "$R3" -gt 0 ]; then
	if [ "${RAMP:-0}" -gt 1 ]; then
		echo "VERDICT: r3_ramp -- r3.x is live and VARIES across the box (R byte, up to $RAMP distinct dwords); the fragment coordinate is in r3 -- WALLPAPER UNBLOCKED once the program reads it"
	else
		echo "VERDICT: r3_constant -- r3.x is live but the box is uniform, so it is a default-filled register and not the coordinate"
	fi
	echo "  observed: $SEEN"
	exit 0
fi

# 8. THE POSITIVE NEGATIVE. 0xff000000 is this program's own dword with all
#    three registers zero, so this is a reading and not a dead pipe: the program
#    ran (A = 0xff) and every probed register is empty.
echo "VERDICT: all_zero -- the program ran (A 0xff on $ZERO histogram(s)) and r1.x, r2.x, r3.x are ALL ZERO; with b639's r0 ~= 1.0 the fragment coordinate is in no probed GPR, so the fault is the GENERATION of the coordinate (COORD_MASK / rasteriser) and not the register id"
echo "  observed: $SEEN"
exit 0
