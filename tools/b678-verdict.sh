#!/bin/bash
# b678 verdict -- IS SRC1's REGID SELECTING A REGISTER, MEASURED IN ONE DRAW?
#
#   tools/b678-verdict.sh [TAG]        (default b678, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS. The token is
#
#       <category>_<reason>
#
# with category one of pass / negative / partial / invalid / gpu. The category
# is the first word so it can be read without a table; the reason is unique per
# outcome so `tools/verdict-exclusive.sh --cover` can prove the coverage set
# reaches every outcome.
#
# WHY THE CATEGORIES EXIST (b678, Defect A's lesson). b677's harness returned
# `partial_measurement` and that was correct -- but the same script had, one
# round earlier, been one line away from reporting `no_variation` from two of
# four families. A verdict that cannot distinguish "the hypothesis is false"
# from "I could not measure it" will eventually report the first while holding
# the second. So:
#
#   pass_*      every precondition held and the tested hypothesis is TRUE
#   negative_*  every precondition held and the tested hypothesis is FALSE
#   partial_*   a required measurement is MISSING; nothing is concluded
#   invalid_*   the test itself was wrong (image, encoding, attribution,
#               degenerate or saturated output); nothing is concluded
#   gpu_*       the GPU did not retire, hang, or lost geometry; nothing is
#               concluded
#
# A missing histogram is NEVER read as a constant. That sentence is the whole
# of Defect A and it is enforced by the order of the checks: coverage is
# established before the discriminator is read, and the discriminator is the
# only branch that can return pass_ or negative_.
#
# WHAT THE DISCRIMINATOR IS. fo11 reads r1, r3, r1 into B, G, R in ONE draw.
#   R == B and G != B   the regid selects: r1 read twice is identical
#   R != B              the regid is ignored (slot order gives B=r1, R=r3)
#   all equal / 0x00 / 0xff   degenerate or saturated: refuse
# See kIr3Disc's comment in OP2GPU8916.cpp for why no number is predicted.

set -u

TAG="${1:-b678}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"

# Every expected value comes from ir3.py, never from this file. If the table
# cannot be read, the verdict refuses rather than guessing an encoding.
if ! READS=$(python3 "$IR3" reads 2>/dev/null); then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py could not be run, so the expected register encodings do not exist and nothing here can be checked"
	exit 2
fi
# b679 -- the table now holds one entry per build, so this script names the
# build it judges instead of taking the current one. Without this a b678
# capture would be checked for coverage of b679's cycle.
CYCLE=$(python3 "$IR3" cycle b678)
DISC=$(python3 "$IR3" disc b678)
SUBJ=$(python3 "$IR3" subjects b678)

if [ ! -f "$L" ]; then
	echo "VERDICT: invalid_no_log -- $L does not exist"
	exit 2
fi

# ---------------------------------------------------------------- 1. identity
# The image must say which build it is. b677's runner refused a boot that died
# before printing its marker, and that refusal is the model: an absent marker
# is not a matching image.
if ! grep -aq 'b678 DIAG ATTRIB + SAMEDRAW REF' "$L"; then
	echo "VERDICT: invalid_wrong_image -- no 'b678 DIAG ATTRIB + SAMEDRAW REF' marker, so this capture was not produced by the b678 kernel"
	exit 1
fi

# ----------------------------------------------------------------- 2. closure
# A silence marker is not proof the cycle finished; only '=== captured' is.
if ! { grep -aq '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null ||
       grep -aq '=== captured ' "$L" ||
       grep -aq '=== captured ' "out/${TAG}-run.log" 2>/dev/null; }; then
	echo "VERDICT: gpu_no_capture -- no '=== captured' in the cycle log, the cycle out or the run log, so the capture was cut short and its last lines are not its last draws"
	exit 1
fi

# ------------------------------------------------------------- 3. the fences
# `ok 1` is not "retired"; the fences are.
RET=$(grep -a 'control:' "$L" | grep -ac 'fences 4/4')
RET=${RET:-0}
if [ "$RET" -eq 0 ]; then
	echo "VERDICT: gpu_no_retire -- 0 control draws reported 'fences 4/4', so the CP never walked past a submission and nothing was measured"
	exit 1
fi

# --------------------------------------------------------- 4. the band exists
BAND=$(grep -a 'b587 M3 surface 2 box 64' "$L")
NBAND=$(printf '%s\n' "$BAND" | grep -c . )
NBAND=${NBAND:-0}
if [ "$NBAND" -eq 0 ]; then
	echo "VERDICT: partial_no_band -- no 'b587 M3 surface 2 box 64' line, so the band draw never ran and no program was measured"
	exit 1
fi

# ------------------------------------------------- 5. geometry, the closed stage
FULL=$(printf '%s\n' "$BAND" | grep -ac 'landed 4 changed 4096/4096')
FULL=${FULL:-0}
if [ "$FULL" -eq 0 ]; then
	echo "VERDICT: gpu_geometry_regressed -- $NBAND band draws reported but none retired with a full 4096/4096 box; geometry is the closed stage and a boot that lost it cannot be read"
	exit 1
fi

# ------------------------------------------- 6. the encoding, from the log itself
# The band line decodes the three SRC1 fields of the program it is about to run.
# Those three numbers are computed from the same literals the page receives, so
# this check asks whether the WORDS still encode the registers the table says.
# b677's defect was exactly this: comments and expectations disagreed with the
# words, and nothing compared them.
BADENC=""
NENC=0
while read -r name mark rb rg rr; do
	[ -z "$name" ] && continue
	line=$(grep -a "b674 BAND .*prog ca_uber_fragment_lp0_cp0_${name} " "$L" | head -1)
	[ -z "$line" ] && continue
	NENC=$((NENC + 1))
	got=$(printf '%s\n' "$line" | sed -n 's/.*-> B r\([0-9]*\)\.[xyzw] G r\([0-9]*\)\.[xyzw] R r\([0-9]*\)\.[xyzw].*/\1 \2 \3/p')
	if [ "$got" != "$rb $rg $rr" ]; then
		BADENC="$BADENC $name(expected $rb/$rg/$rr, log '${got:-none}')"
	fi
done <<EOF
$READS
EOF
if [ -n "$BADENC" ]; then
	echo "VERDICT: invalid_register_encoding -- the instruction words in the image do not encode the registers the table expects:$BADENC . Every expected dword in this project is derived from that mapping, so this boot measures registers it cannot name"
	exit 1
fi
if [ "$NENC" -eq 0 ]; then
	echo "VERDICT: partial_no_encoding_evidence -- the band ran but no 'b674 BAND ... -> B r? G r? R r?' line exists, so the words that ran cannot be tied to the registers they name"
	exit 1
fi

# ------------------------------------- 7. join every measurement to its draw
# The join key is the sequence number the draw itself reported. It is a claim:
# drawSurface() submits a control and then a surface, so a band line spanning
# seq a..b must have its SURFACE histogram at seq b-1. A histogram that sits
# outside every band range belongs to no draw this boot can name, and that is
# the b676 run 1 defect (a right-looking number from the wrong program).
HIST=$(grep -a ': surface histogram:' "$L" | sed -n 's/.*: surface histogram: \([0-9]*\) distinct in \([0-9]*\) changed dwords -- \(0x[0-9a-f]*\) x\([0-9]*\).*seq \([0-9]*\) box \([0-9]*\) stride \([0-9]*\) tgt \(0x[0-9a-f]*\).*/\5 \1 \2 \3 \4 \6 \8/p')
if [ -z "$HIST" ]; then
	echo "VERDICT: partial_no_histogram -- the capture contains no 'surface histogram:' line at all, so nothing was measured; a missing histogram is not a constant reading"
	exit 1
fi

MIS=""
JOINED=""
while IFS=' ' read -r seq0 seq1 prog landed changed; do
	[ -z "${prog:-}" ] && continue
	[ "$landed" = "4" ] || continue
	want=$((seq1 - 1))
	rec=$(printf '%s\n' "$HIST" | awk -v s="$want" '$1 == s')
	if [ -z "$rec" ]; then
		JOINED="$JOINED
MISSING $prog $want"
		continue
	fi
	JOINED="$JOINED
OK $prog $rec"
done <<EOF
$(printf '%s\n' "$BAND" | sed -n 's/.*landed \([0-9]*\) changed \([0-9]*\)\/[0-9]* .*seq \([0-9]*\)\.\.\([0-9]*\) prog ca_uber_fragment_lp0_cp0_\([a-z0-9]*\).*/\3 \4 \5 \1 \2/p')
EOF

# EVERY SUBJECT MUST BELONG TO A BAND DRAW. A subject is a dword that a
# diagnostic program could have written: its A byte is that program's marker and
# it is not one of the words that FORGES that marker (fo2 writes 0x40404040, all
# four channels 0.25, which carries A = 0x40 -- the b678 capture shows the
# client's quad doing exactly that). A histogram that is not a subject is not a
# measurement of a program at all: the first-ten-draws and client-quad lines are
# the b590 and b671 measurements, preserved on purpose, and they are correctly
# not attributable to a band draw. The fault this check exists for is a
# HISTOGRAM THAT LOOKS LIKE A SUBJECT AND BELONGS TO NO DRAW -- the b676 run 1
# defect, where fo3's dword was read as fo6's answer.
is_subject() {
	local dw="$1" name mark ex
	while read -r name mark ex; do
		[ -z "$name" ] && continue
		[ "$(( (dw >> 24) & 0xff ))" = "$((mark))" ] || continue
		case ",$ex," in
		*,0x$(printf '%08x' "$((dw))"),*) continue ;;
		esac
		return 0
	done <<EOF4
$SUBJ
EOF4
	return 1
}

ORPH=""
while IFS=' ' read -r seq rest; do
	[ -z "$seq" ] && continue
	found=0
	while IFS=' ' read -r s0 s1 p l c; do
		[ -z "${p:-}" ] && continue
		if [ "$seq" -eq $((s1 - 1)) ] && [ "$l" = "4" ]; then
			found=1
		fi
	done <<EOF2
$(printf '%s\n' "$BAND" | sed -n 's/.*landed \([0-9]*\) changed \([0-9]*\)\/[0-9]* .*seq \([0-9]*\)\.\.\([0-9]*\) prog ca_uber_fragment_lp0_cp0_\([a-z0-9]*\).*/\3 \4 \5 \1 \2/p')
EOF2
	if [ "$found" -eq 0 ]; then
		# the dword is field 4 of the HIST record for this seq
		dwo=$(printf '%s\n' "$HIST" | awk -v s="$seq" '$1 == s { print $4; exit }')
		if is_subject "$dwo"; then
			ORPH="$ORPH $seq($dwo)"
		fi
	fi
done <<EOF3
$HIST
EOF3
if [ -n "$ORPH" ]; then
	echo "VERDICT: invalid_misattributed -- surface histogram(s)$ORPH carry a diagnostic program's marker yet belong to no band draw's surface submission, so a measured dword that looks like a subject cannot be attributed to the draw that produced it"
	exit 1
fi

# ------------------------------------------------------- 8. content vs. marker
# A joined record must carry the A byte of the program the draw NAMED. If it
# carries another program's marker, the page did not hold the program the band
# asked for and every reading in this boot describes something else.
BADVAL=""
MK=""
for name in $CYCLE; do
	rec=$(printf '%s\n' "$JOINED" | awk -v p="$name" '$1 == "OK" && $2 == p { print $3, $4, $5, $6; exit }')
	[ -z "$rec" ] && continue
	set -- $rec
	dw="$4"
	gotmark=$(( (dw >> 24) & 0xff ))
	wantmark=$(printf '%s\n' "$READS" | awk -v p="$name" '$1 == p { print $2 }')
	if [ "$gotmark" != "$((wantmark))" ]; then
		BADVAL="$BADVAL $name(expected $wantmark, dword $dw)"
	fi
	MK="$MK$gotmark $name
"
done
# One marker byte, one program. Checked with awk because /bin/bash on macOS is
# 3.2 and has no associative arrays.
DUP=$(printf '%s' "$MK" | awk 'NF == 2 { if ($1 in owner && owner[$1] != $2) { printf " 0x%02x(%s/%s)", $1, owner[$1], $2 } owner[$1] = $2 }')
if [ -n "$DUP" ]; then
	echo "VERDICT: invalid_duplicate_marker -- two different programs produced the same marker byte:$DUP . Attribution is by marker, so a shared marker makes both readings unattributable"
	exit 1
fi
if [ -n "$BADVAL" ]; then
	echo "VERDICT: invalid_wrong_value -- a joined measurement carries a different program's marker:$BADVAL . The page did not hold the program the draw named, so this boot describes another program"
	exit 1
fi

# ------------------------------------------------------------- 9. coverage
COV=""
for name in $CYCLE; do
	if ! printf '%s\n' "$JOINED" | awk -v p="$name" '$1 == "OK" && $2 == p { f = 1 } END { exit !f }'; then
		COV="$COV $name"
	fi
done
if [ -n "$COV" ]; then
	echo "VERDICT: partial_missing_program -- no attributed histogram for:$COV . The program ran but its measurement is missing, and a missing measurement is not a constant one"
	exit 1
fi

# ------------------------------------------------------- 10. the discriminator
# The only branch that can conclude anything. Every earlier branch returned.
rec=$(printf '%s\n' "$JOINED" | awk -v p="$DISC" '$1 == "OK" && $2 == p { print $3, $4, $5, $6; exit }')
set -- $rec
distinct="$2"; dw="$4"

if [ "$distinct" -gt 1 ]; then
	# a ramp: report it as a ramp, and check B == R at every sampled position.
	# The six positions are the line's own r0/rm samples, so this is a paired
	# comparison at six points rather than a multiset comparison.
	line=$(grep -a ': surface histogram:' "$L" | awk -v s="$(( $(printf '%s\n' "$JOINED" | awk -v p="$DISC" '$1=="OK"&&$2==p{print $3; exit}') ))" 'index($0, " seq " s " ") > 0' | head -1)
	pairs=$(printf '%s\n' "$line" | sed -n 's/.*r0 \(0x[0-9a-f]*\) \(0x[0-9a-f]*\) \(0x[0-9a-f]*\) rm \(0x[0-9a-f]*\) \(0x[0-9a-f]*\) \(0x[0-9a-f]*\).*/\1 \2 \3 \4 \5 \6/p')
	bad=0
	for v in $pairs; do
		n=$((v))
		b=$(( n & 0xff )); r=$(( (n >> 16) & 0xff ))
		[ "$b" = "$r" ] || bad=$((bad + 1))
	done
	if [ "$bad" -ne 0 ]; then
		echo "VERDICT: invalid_varying_unpaired -- $DISC's output varies across the box ($distinct distinct) but B and R differ at $bad of the six sampled positions, so the two reads of r1 are NOT the same value and the regid question cannot be read from this output"
		exit 1
	fi
	echo "VERDICT: pass_varying -- $DISC's output varies across the box ($distinct distinct dwords) with B == R at all six sampled positions, so r1 read twice is identical, the regid is honoured, AND a value varies per fragment; which value that is, is b679/b681's question"
	exit 0
fi

n=$((dw))
b=$(( n & 0xff )); g=$(( (n >> 8) & 0xff )); r=$(( (n >> 16) & 0xff ))
if [ "$b" -eq 0 ] && [ "$g" -eq 0 ] && [ "$r" -eq 0 ]; then
	echo "VERDICT: invalid_degenerate -- $DISC returned $dw, i.e. all three probed registers read ZERO, so B == R proves nothing (every register is equal) and the regid question is not answered"
	exit 1
fi
if [ "$b" -eq 255 ] && [ "$g" -eq 255 ] && [ "$r" -eq 255 ]; then
	echo "VERDICT: invalid_saturated -- $DISC returned $dw, i.e. all three channels saturated to 0xff, so distinct values may have collapsed into one byte and B == R cannot distinguish 'same register' from 'both clipped'"
	exit 1
fi
if [ "$b" -eq "$r" ] && [ "$g" -ne "$b" ]; then
	echo "VERDICT: pass_regid_honoured -- $DISC returned $dw: B == R (0x$(printf '%02x' "$b"), r1 read twice) and G != B (0x$(printf '%02x' "$g"), r3), in one draw with one instruction, so SRC1's regid SELECTS the register. All four families were attributed by marker; the register file is addressable, and b679 can now ask what is IN it"
	exit 0
fi
if [ "$b" -ne "$r" ]; then
	echo "VERDICT: negative_regid_ignored -- $DISC returned $dw: B = 0x$(printf '%02x' "$b") and R = 0x$(printf '%02x' "$r") differ, but both read r1, so the SRC1 regid is IGNORED and the fragment stage reads registers by SLOT. Every scan reading in this project describes a register it does not name, and the 'not in any probed GPR' conclusion must be withdrawn"
	exit 0
fi
echo "VERDICT: invalid_degenerate -- $DISC returned $dw, i.e. B == G == R with a non-zero value, so the three probed registers are equal in this draw and B == R cannot separate 'same register' from 'three equal registers'"
exit 1
