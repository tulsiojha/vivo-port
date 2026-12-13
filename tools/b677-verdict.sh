#!/bin/sh
#
# *** SUPERSEDED IN PART BY docs/11 §7.229 -- READ BEFORE TRUSTING AN OUTCOME. ***
# This script is kept byte-for-byte as the harness that produced the recorded
# b677 verdict. Its discriminator branch is WRONG: `kIr3ScanDEF` reads
# (r1,r3,r2) under the measured `regid = 4*reg`, not (r3,r1,r2) as its comments
# claimed, so the expected dwords below are both mis-derived. Its reference
# values also came from earlier draws whose contents drifted within this very
# capture. `regid_ignored`, `discriminator_missing`, `no_variation` and
# `variation_seen` are therefore NOT interpretable. The refusal this script
# returned for b677 (`partial_measurement`) is unaffected and stands.
#
# b677 verdict -- IS A FRAGMENT COORDINATE WRITTEN TO ANY UNPROBED GPR?
#
# THE EXPERIMENT. One boot, four fragment programs (fo7-fo10), cycled one per
# band draw. fo7 reads r4,r5,r6; fo8 reads r7,r8,r9; fo9 reads r10,r11,r12.
# fo10 was REPURPOSED in build 2: run 1's fo7 and fo8 both returned fo6's RGB,
# so fo10 now reads the SAME r1,r2,r3 in a DIFFERENT order to decide whether
# SRC1's regid selects a register at all. The three scanners write B,G,R with
# the SAME `mul ..., c0.x` and the SAME c0.x that b674 used, so a reading is
# directly comparable with the last three boots. Each program carries its own
# alpha marker: 0x60, 0x70, 0x80, 0x90.
#
# WHY. §7.228 left two readings of b674/b675/b676: the coordinate is not
# generated for this primitive (a306-vs-a3xx divergence), or it is delivered to
# a register this instrument has never looked at. `r0` was closed by b639 and
# `r1`-`r3` by b674; **r4-r15 had never been read by any program in this
# file**. The two readings differ in one way: if the value is written anywhere,
# one of these registers varies across fragments; if nothing is written
# anywhere, every one of them is constant.
#
# ATTRIBUTION IS BY MARKER BYTE, NOT BY POSITION. Each program's dword is
# `A<<24 | R<<16 | G<<8 | B` with A = its own marker, so a histogram line names
# the program that produced it. This is the fix for the defect that produced a
# false `centre_survives` in b676 run 1, where histograms were attributed to
# whichever marker line happened to precede them. Nothing here depends on line
# order.
#
# WHAT A POSITIVE WOULD AND WOULD NOT MEAN. A family with more than one distinct
# dword proves a VALUE IS BEING WRITTEN to that register -- it does not by
# itself prove the value is the fragment coordinate. That is the next question,
# not this one. The verdict says `variation_seen` and names the families.

TAG="${1:-b677}"
L="out/${TAG}-cycle.log"

if [ ! -f "$L" ]; then
	echo "VERDICT: no_log -- $L does not exist"
	exit 1
fi

# 1. THE IMAGE MUST IDENTIFY ITSELF. b676's transform is OFF in this build, so
#    without this line the capture is indistinguishable from a b674 boot.
if ! grep -aq 'b677 SCAN r4-r12 + DISCRIM' "$L"; then
	echo "VERDICT: wrong_image -- no 'b677 SCAN r4-r12 + DISCRIM' marker, so this is not the b677 build-2 kernel"
	exit 1
fi

# 2. THE CAPTURE MUST BE CLOSED.
MARK=$( { grep -a '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null
          grep -a '=== captured ' "$L" 2>/dev/null
          grep -a '=== captured ' "out/${TAG}-run.log" 2>/dev/null; } | tail -1)
if [ -z "$MARK" ]; then
	echo "VERDICT: no_capture -- no '=== captured' in the ring, the cycle log or the run log"
	exit 1
fi

# 3. A DRAW THAT DID NOT RETIRE PROVED NOTHING.
RET=$(grep -a 'control:' "$L" | grep -ac 'fences 4/4')
RET=${RET:-0}
if [ "$RET" -eq 0 ]; then
	echo "VERDICT: no_retire -- 0 control draws reported 'fences 4/4'"
	exit 1
fi

# 4. THE BAND'S DRAW MUST HAVE RUN AND FILLED THE BOX. Geometry is the closed
#    stage; b676's transform is off, so this should be the b674 geometry.
M3=$(grep -ac 'b587 M3 surface 2 box 64' "$L")
M3=${M3:-0}
if [ "$M3" -eq 0 ]; then
	echo "VERDICT: no_band -- no 'b587 M3 surface 2 box 64' line; the band draw never reported"
	exit 1
fi
FULL=$(grep -a 'b587 M3 surface 2 box 64' "$L" | grep -ac 'changed 4096/4096')
FULL=${FULL:-0}
if [ "$FULL" -eq 0 ]; then
	echo "VERDICT: geometry_regressed -- the band draw reported but none of its $M3 reading(s) filled the box; geometry is the closed stage and a boot that lost it cannot be read"
	exit 1
fi

# 5. ALL FOUR PROGRAMS MUST HAVE RUN. A sweep of two families is not the
#    experiment, and reporting its result as "r4-r15 are constant" would be a
#    claim about registers that were never read.
NPROG=0
for f in fo7 fo8 fo9 fo10; do
	if grep -aq "b674 BAND .*prog ca_uber_fragment_lp0_cp0_${f} " "$L"; then
		NPROG=$((NPROG + 1))
	fi
done
if [ "$NPROG" -lt 4 ]; then
	echo "VERDICT: partial_sweep -- only $NPROG of the 4 scan programs (fo7-fo10) ran; the registers of the missing programs were never read, so this boot cannot say they are constant"
	exit 1
fi

# 6. THE MEASUREMENT. Family = the dword's marker byte. Only the four markers
#    this build defines are read; everything else in the capture belongs to
#    another program and is not the subject.
HIST=$(grep -a 'surface histogram:' "$L" \
    | sed -n 's/.*surface histogram: \([0-9]*\) distinct in [0-9]* changed dwords -- \(0x[0-9a-f]*\).*/\1 \2/p')

REPORT=""
SEEN=0
VARY=""
if [ -z "$HIST" ]; then
	echo "VERDICT: no_histogram -- the capture contains no 'surface histogram:' line at all, so nothing was measured; a missing histogram is not a constant reading"
	exit 1
fi
for m in 60 70 80 90; do
	# widest reading in this family
	W=$(printf '%s\n' "$HIST" | awk -v p="0x$m" 'index($2, p) == 1 { print $1 }' | sort -n | tail -1)
	if [ -z "$W" ]; then
		continue
	fi
	SEEN=$((SEEN + 1))
	REPORT="$REPORT $m:$W"
	if [ "$W" -ge 2 ]; then
		VARY="$VARY $m"
	fi
done

if [ "$SEEN" -eq 0 ]; then
	echo "VERDICT: no_subject_histogram -- all four programs ran but NO surface histogram carries any of the four markers (0x60/0x70/0x80/0x90), so none of the scanned registers was measured; reading another program's dwords as the subject is how b676 run 1 produced a false result"
	echo "  observed: $(printf '%s\n' "$HIST" | awk '{print $2}' | sort -u | tr '\n' ' ')"
	exit 1
fi

if [ "$SEEN" -lt 4 ]; then
	echo "VERDICT: partial_measurement -- $SEEN of 4 marker families produced a histogram ($REPORT ); the missing families' registers were not measured and cannot be called constant"
	exit 1
fi

# 7. THE DISCRIMINATOR, BEFORE ANY INTERPRETATION. fo10 reads r3 into B and
#    r1/r2 into G/R -- the same registers as fo6, in a different order. If the
#    SRC1 regid is honoured the dword is 0x90000080; if the hardware ignores it
#    and keeps reading r1,r2,r3 by slot, the dword is 0x90800000. Every scan
#    reading in this project depends on which of those is true.
#
#    ONLY THE NEGATIVE STOPS THE RUN. If the regid is ignored, the sweep's other
#    readings describe registers they do not name and must not be interpreted.
#    If it is honoured, that is a PREMISE being confirmed, not the finding --
#    short-circuiting on it would make `no_variation` unreachable and turn a
#    passing precondition into a result.
D10=$(printf '%s\n' "$HIST" | awk 'index($2, "0x90") == 1 { print $2 }' | sort -u | tr '\n' ' ')
case "$D10" in
*0x90800000*)
	echo "VERDICT: regid_ignored -- fo10 asked for r3 in B and r1/r2 in G/R but returned 0x90800000, i.e. the values of r1,r2,r3 in SLOT order, so SRC1's regid is NOT selecting the register and every mul reads r1-r3 regardless of what the program asks for; that invalidates the sweep's other readings and means the 'in no probed GPR' conclusion rests on an instrument that cannot address a register"
	exit 0
	;;
*0x90000080*)
	HONOURED=1
	;;
*)
	echo "VERDICT: discriminator_missing -- the 0x90 family reported neither 0x90000080 nor 0x90800000 (saw: ${D10:-none}), so whether SRC1's regid selects the register is still unknown and the sweep's readings cannot be interpreted"
	exit 1
	;;
esac

if [ -n "$VARY" ]; then
	echo "VERDICT: variation_seen -- with the regid confirmed honoured (fo10 read r3 into B, 0x90000080), at least one scanned register family varies across fragments (marker:widest-distinct$REPORT ; varying:$VARY ), so a value IS being written to those registers; that proves a write, not that the value is the fragment coordinate, and the next step is to read WHICH values and whether they ramp across the row"
	exit 0
fi

echo "VERDICT: no_variation -- with the regid confirmed honoured (fo10 read r3 into B, 0x90000080), all four families were measured and each reads a single distinct dword (marker:widest-distinct$REPORT ), so NOTHING is being written to any of r4-r12; combined with r0-r3 from b639/b674 this closes the whole probed register file and makes 'the coordinate is not generated for this primitive' the remaining explanation, i.e. an a306-vs-a3xx divergence rather than a routing fault"
exit 0
