#!/bin/sh
#
# b675 verdict -- DOES COORD_MASK DO ANYTHING OBSERVABLE ON A306?
#
# THE EXPERIMENT. One boot, one program (fo6, unchanged from b674), one geometry.
# The only thing that varies is RB_RENDER_CONTROL.COORD_MASK on the band's OWN
# stream: even band draws keep X|Y|Z|W (0x3c000), odd band draws clear all four.
# Both groups are in the same capture, so the control is internal and nothing
# outside the band changes.
#
# WHY THIS QUESTION. b674 measured r1.x, r2.x, r3.x with no sampler in the path
# and found r1 = r2 = 0, r3 a constant near 623. b639 had already solved
# r0 ~= 1.0. The coordinate is in no probed GPR. Every boot so far has had the
# mask ON, so "the mask is the enable and the coordinate lands somewhere else"
# and "the mask is inert on this part" have never been distinguishable.
#
# ATTRIBUTION IS POSITIONAL, AND THAT IS THE FRAGILE PART. A histogram line does
# not carry the mask value. It carries the dword. The MASKTOGGLE line is printed
# in drawPrepare() -- BEFORE the draw -- and the histogram is printed after that
# draw retires, so a histogram belongs to the most recent MASKTOGGLE group. This
# is stated here rather than buried, because if the emitter ever moves the
# histogram before the toggle line, this harness silently mis-attributes and
# reports a comparison between the wrong two sets.
#
# THE FOUR OUTCOMES ARE KEPT APART, and none of them is "the rasteriser is
# broken". A mask that changes nothing through this instrument says the
# instrument cannot see it, which is not the same as the hardware ignoring it.

TAG="${1:-b675}"
L="out/${TAG}-cycle.log"

if [ ! -f "$L" ]; then
	echo "VERDICT: no_log -- $L does not exist"
	exit 1
fi

# 1. THE IMAGE MUST IDENTIFY ITSELF.
if ! grep -aq 'b675 MASKTOGGLE' "$L"; then
	echo "VERDICT: wrong_image -- no 'b675 MASKTOGGLE' marker, so this is not the b675 kernel"
	exit 1
fi

# 2. THE CAPTURE MUST BE CLOSED. The marker goes to the runner's stdout, never
#    into the ring.
MARK=$( { grep -a '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null
          grep -a '=== captured ' "$L" 2>/dev/null
          grep -a '=== captured ' "out/${TAG}-run.log" 2>/dev/null; } | tail -1)
if [ -z "$MARK" ]; then
	echo "VERDICT: no_capture -- no '=== captured' in the ring, the cycle log or the run log"
	exit 1
fi

# 3. BOTH GROUPS MUST EXIST. A boot with only one mask value is not a
#    comparison and must refuse rather than report the single group as a result.
SETN=$(grep -ac 'b675 MASKTOGGLE.*COORD_MASK SET' "$L")
CLRN=$(grep -ac 'b675 MASKTOGGLE.*COORD_MASK CLEARED' "$L")
SETN=${SETN:-0}; CLRN=${CLRN:-0}
if [ "$SETN" -eq 0 ] || [ "$CLRN" -eq 0 ]; then
	echo "VERDICT: no_control -- $SETN SET draw(s) and $CLRN CLEARED draw(s); a comparison needs both groups, so this boot cannot separate the two hypotheses"
	exit 1
fi

# 4. THE PROGRAM MUST BE THE UNCHANGED ONE. b675 varies the mask and nothing
#    else, so the band must still be running fo6's three SRC1 dwords. If it is
#    not, this boot changed two variables and neither answer is clean.
BAND=$(grep -ac 'b674 BAND .*src1 0x10100004 0x10100008 0x1010000c' "$L")
BAND=${BAND:-0}
if [ "$BAND" -lt 1 ]; then
	echo "VERDICT: wrong_program -- the band did not report fo6's SRC1 dwords, so the program changed as well as the mask and this is not a one-variable experiment"
	exit 1
fi

# 5. A DRAW THAT DID NOT RETIRE PROVED NOTHING.
RET=$(grep -a 'control:' "$L" | grep -ac 'fences 4/4')
RET=${RET:-0}
if [ "$RET" -eq 0 ]; then
	echo "VERDICT: no_retire -- 0 control draws reported 'fences 4/4'"
	exit 1
fi

# 6. THE PRECONDITION. A uniform reading is evidence only if the box is wider
#    than one dword. `-eq 1`, not `-le 1` -- no histograms also reports 0.
WIDEST=$(grep -ao 'histogram: [0-9]* distinct in [0-9]* changed' "$L" \
    | sed 's/.* in \([0-9]*\) changed/\1/' | sort -n | tail -1)
WIDEST=${WIDEST:-0}
if [ "$WIDEST" -eq 1 ]; then
	echo "VERDICT: box_too_small -- the widest histogram covers 1 changed dword; every program would look uniform"
	exit 1
fi

# 7. THE MEASUREMENT. Walk the log in order, attributing each histogram to the
#    group of the most recent MASKTOGGLE line.
PAIR=$(awk '
	/b675 MASKTOGGLE/ {
		if ($0 ~ /COORD_MASK SET/) g = "SET"
		else if ($0 ~ /COORD_MASK CLEARED/) g = "CLEARED"
		next
	}
	/histogram: .*-- 0x/ {
		if (g == "") next
		line = $0
		sub(/.*-- /, "", line)
		dw = line
		sub(/ .*/, "", dw)
		#
		# ONLY THE fo6 DWORDS MAY BE COMPARED. Positional attribution is
		# coarse: every control, arm and sweep histogram that happens to
		# fall inside a CLEARED window gets attributed to CLEARED. The
		# first version of this filter did not restrict the family, so the
		# CLEARED bucket collected 223 x 0xff800000, 62 empties and the
		# fo2/fo3 dwords, the two sets differed, and the harness reported
		# mask_honoured -- a false positive produced entirely by sampling.
		#
		# The band dword appeared exactly TWICE IN EACH GROUP and
		# was identical. A criterion that a difference in the number of
		# unrelated draws can satisfy is not a criterion.
		#
		# fo6 writes A = 0x40; fo2 (kIr3MovQuarter) is 0x40404040 and is
		# excluded by value, the same exclusion the b674 harness needed.
		#
		if (dw !~ /^0x40/) next
		if (dw == "0x40404040") next
		seen[g " " dw] = 1
		n[g]++
	}
	END {
		ns = 0; nc = 0
		for (k in seen) {
			split(k, p, " ")
			if (p[1] == "SET") { s[ns++] = p[2] }
			else if (p[1] == "CLEARED") { c[nc++] = p[2] }
		}
		# canonical, order-independent set comparison
		ss = ""; for (i = 0; i < ns; i++) ss = ss s[i] " "
		cs = ""; for (i = 0; i < nc; i++) cs = cs c[i] " "
		cmd = "printf \"%s\" \"" ss "\" | tr \" \" \"\\n\" | sort | uniq | tr \"\\n\" \" \""
		ss = ""; while ((cmd | getline x) > 0) ss = ss x; close(cmd)
		cmd = "printf \"%s\" \"" cs "\" | tr \" \" \"\\n\" | sort | uniq | tr \"\\n\" \" \""
		cs = ""; while ((cmd | getline x) > 0) cs = cs x; close(cmd)
		printf "%d|%d|%s|%s\n", ns, nc, ss, cs
	}
' "$L")

NS=$(echo "$PAIR" | cut -d'|' -f1)
NC=$(echo "$PAIR" | cut -d'|' -f2)
SSET=$(echo "$PAIR" | cut -d'|' -f3)
CSET=$(echo "$PAIR" | cut -d'|' -f4)
NS=${NS:-0}; NC=${NC:-0}

if [ "$NS" -eq 0 ] || [ "$NC" -eq 0 ]; then
	echo "VERDICT: no_histogram -- the SET group produced $NS distinct dword(s) and the CLEARED group $NC; no histogram was attributed to at least one group, so nothing was compared"
	exit 1
fi

if [ "$SSET" != "$CSET" ]; then
	echo "VERDICT: mask_honoured -- the two groups produced DIFFERENT dword sets, so COORD_MASK reaches the coordinate path on this part; the fault is downstream of the mask -- routing, or the register the rasteriser writes -- and the next experiment is a wider register scan, not another mask value"
	echo "  SET:     $SSET"
	echo "  CLEARED: $CSET"
	exit 0
fi

echo "VERDICT: mask_inert -- both groups produced the SAME dword set ($SSET) across $NS vs $NC distinct readings, so COORD_MASK has no observable effect through this instrument; that does NOT prove the bit is ignored by the hardware, only that it does not reach the registers fo6 reads, and it means 'turn COORD_MASK on' has never been evidence of anything -- the enable must be sought in HLSQ, PA/SU setup, or the a306 divergence from fd3"
exit 0
