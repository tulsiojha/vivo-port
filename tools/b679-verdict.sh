#!/bin/bash
# b679 verdict -- DOES CAT1's SOURCE FIELD SELECT A REGISTER?
#
#   tools/b679-verdict.sh [TAG]        (default b679, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS. The token is <category>_<reason> with
# category one of pass / negative / partial / invalid / gpu.
#
# THE BUILD IS READ FROM THE CAPTURE, NOT FROM THE ARGUMENT. The image prints
# one identity line and ir3.py holds one table per build (tag|identity, cycle,
# discriminator). So this script judges a b678 capture with b678's program
# table and a b679 capture with b679's, and there is no way to hand it the
# wrong one. `TAG` only names the file.
#
# WHAT IS NEW IN b679, AND WHY EACH GUARD EXISTS.
#
# b678 established that cat2's SRC1 regid does not select a register: fo11 read
# r1, r3, r1 into B, G, R and returned B = 0x00, R = 0x40 -- both instructions
# naming r1, so an honoured field forces B == R and they differed. b679 asks the
# same question through cat1, whose source FORM lives in bits 53:54 of the high
# dword instead of in a 16-bit multisrc marker.
#
# The equality test is unchanged, and it is still sound in the same direction:
# if the field were honoured, B and R are the same instruction on the same
# register and CANNOT differ, so B != R is proof of ignoring.
#
# But `mov` is a BIT COPY where `mul` was scaled by c1.x = 1/1242, so the
# values are unscaled and anything at or above 1.0 saturates to 0xff. Three new
# guards follow from that, and each of them REFUSES rather than concludes:
#
#   invalid_cat1_saturated_pair   B == R == 0xff. Under `honoured` that means
#       r1 >= 1.0; under `ignored` it means slot1 and slot3 both >= 1.0. The
#       two are the same observation, so the equality cannot separate them.
#       (B == 0xff with R != 0xff is NOT refused: honoured forces B == R, so
#       that combination is a sound negative. Only the pair is ambiguous.)
#
#   invalid_mov_noop   no byte of the dword is 0xff. The mov is a bit copy and
#       the control program in the same boot shows the third slot at ~311, so a
#       mov that executed must put 0xff in one of the three channels. If none
#       is 0xff the instruction did not execute and the output is stale -- which
#       would otherwise look exactly like "the field is ignored".
#
#   invalid_control_changed   the cat2 program with the SAME three fields no
#       longer reports B != R. That path is not touched by b679, so if it moved
#       in this boot the cat1 reading is not comparable with b678's.
#
# A missing histogram is NEVER read as a constant. Coverage is established
# before the discriminator is read, and the discriminator is the only branch
# that can return pass_ or negative_.

set -u

TAG="${1:-b679}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"

if ! READS=$(python3 "$IR3" reads 2>/dev/null); then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py could not be run, so the expected register encodings do not exist and nothing here can be checked"
	exit 2
fi

if [ ! -f "$L" ]; then
	echo "VERDICT: invalid_no_log -- $L does not exist"
	exit 2
fi

# ---------------------------------------------------------------- 1. identity
# The image must say which build it is, and the line it prints selects the
# program table this capture is judged against. An absent identity is not a
# matching image: b677's runner refused a boot that died before its marker, and
# that refusal is the model.
BUILD=""
while IFS='|' read -r tag ident; do
	[ -z "${tag:-}" ] && continue
	if grep -aqF "$ident" "$L"; then
		BUILD="$tag"
		break
	fi
done <<EOF
$(python3 "$IR3" builds)
EOF
if [ -z "$BUILD" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture carries no build identity line that tools/ir3.py knows, so no program table applies to it and its draws cannot be named"
	exit 1
fi

CYCLE=$(python3 "$IR3" cycle "$BUILD")
DISC=$(python3 "$IR3" disc "$BUILD")
SUBJ=$(python3 "$IR3" subjects "$BUILD")
CTRL=$(python3 "$IR3" control "$BUILD")
DCAT=$(python3 "$IR3" cat "$DISC")
CTRL=${CTRL:-}

# ----------------------------------------------------------------- 2. closure
if ! { grep -aq '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null ||
       grep -aq '=== captured ' "$L" ||
       grep -aq '=== captured ' "out/${TAG}-run.log" 2>/dev/null; }; then
	echo "VERDICT: gpu_no_capture -- no '=== captured' in the cycle log, the cycle out or the run log, so the capture was cut short and its last lines are not its last draws"
	exit 1
fi

# ------------------------------------------------------------- 3. the fences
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
# Two facts about each program, both computed by the driver from the SAME
# literals it submits: the three source fields, and -- new in b679 -- the
# instruction CATEGORY of each of the three reads. A page holding the wrong
# program shows both wrong, and the category is the one that separates fo11
# from fo12 before any dword is read.
BADENC=""
BADCAT=""
NCAT=0
NENC=0
while read -r name mark rb rg rr; do
	[ -z "$name" ] && continue
	line=$(grep -a "b674 BAND .*prog ca_uber_fragment_lp0_cp0_${name} " "$L" | head -1)
	[ -z "$line" ] && continue
	NENC=$((NENC + 1))
	got=$(printf '%s\n' "$line" | sed -n 's/.*-> B r\([0-9]*\)\.[xyzw] G r\([0-9]*\)\.[xyzw] R r\([0-9]*\)\.[xyzw].*/\1 \2 \3/p')
	if [ "$got" != "$rb $rg $rr" ]; then
		BADENC="$BADENC $name(registers: expected $rb/$rg/$rr, log '${got:-none}')"
	fi
	# the category, if this build's driver prints it
	gcat=$(printf '%s\n' "$line" | sed -n 's/.* cat \([0-9]\)\([0-9]\)\([0-9]\) .*/\1 \2 \3/p')
	if [ -n "$gcat" ]; then
		NCAT=$((NCAT + 1))
		want=$(python3 "$IR3" cat "$name")
		if [ "$gcat" != "$want $want $want" ]; then
			BADCAT="$BADCAT $name(expected $want/$want/$want, log '$gcat')"
		fi
	fi
done <<EOF
$READS
EOF
if [ -n "$BADENC" ]; then
	echo "VERDICT: invalid_register_encoding -- the instruction words in the image do not encode what the table expects:$BADENC . Every expected dword in this project is derived from that mapping, so this boot measures registers it cannot name"
	exit 1
fi
if [ -n "$BADCAT" ]; then
	echo "VERDICT: invalid_category_encoding -- the draw named a program of one instruction category and the words in the page are of another:$BADCAT . The register fields can be right while the category is wrong, and a cat2 word cannot answer a cat1 question, so this boot measured a different instruction from the one it names"
	exit 1
fi
if [ "$NENC" -eq 0 ]; then
	echo "VERDICT: partial_no_encoding_evidence -- the band ran but no 'b674 BAND ... -> B r? G r? R r?' line exists, so the words that ran cannot be tied to the registers they name"
	exit 1
fi
if [ "$DCAT" != "2" ] && [ "$NCAT" -eq 0 ]; then
	echo "VERDICT: partial_no_category_evidence -- the discriminator is a cat$DCAT program and the capture prints no instruction category, so nothing in this log says which category the draw ran"
	exit 1
fi

# ------------------------------------- 7. join every measurement to its draw
HIST=$(grep -a ': surface histogram:' "$L" | sed -n 's/.*: surface histogram: \([0-9]*\) distinct in \([0-9]*\) changed dwords -- \(0x[0-9a-f]*\) x\([0-9]*\).*seq \([0-9]*\) box \([0-9]*\) stride \([0-9]*\) tgt \(0x[0-9a-f]*\).*/\5 \1 \2 \3 \4 \6 \8/p')
if [ -z "$HIST" ]; then
	echo "VERDICT: partial_no_histogram -- the capture contains no 'surface histogram:' line at all, so nothing was measured; a missing histogram is not a constant reading"
	exit 1
fi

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

# EVERY SUBJECT MUST BELONG TO A BAND DRAW. A subject is a dword that a program
# THIS IMAGE can run could have written: its A byte is that program's marker and
# it is not one of the words that FORGES that marker (fo2 writes 0x40404040, all
# four channels 0.25, which carries A = 0x40 -- the b678 capture shows the
# client's own quad doing exactly that). The first-ten-draws and client-quad
# lines are the b590 and b671 measurements, preserved on purpose, and they are
# correctly not attributable to a band draw.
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

# ------------------------------------------------ 10. the cat2 control, in-boot
# Only for a cat1 discriminator. The control is the cat2 program with the SAME
# three fields, so it answers "did the other path move in this boot?" without
# reaching across a boot boundary.
CTRLDW=""
CTRLR=0
if [ -n "$CTRL" ]; then
	rec=$(printf '%s\n' "$JOINED" | awk -v p="$CTRL" '$1 == "OK" && $2 == p { print $3, $4, $5, $6; exit }')
	if [ -z "$rec" ]; then
		echo "VERDICT: partial_missing_control -- $CTRL is the same-boot control for $DISC (same three fields, cat2) and it has no attributed histogram, so this boot has nothing to compare the cat1 reading against"
		exit 1
	fi
	set -- $rec
	CTRLDW="$4"
	cb=$(( CTRLDW & 0xff )); cr=$(( (CTRLDW >> 16) & 0xff ))
	CTRLR=$cr
	if [ "$cb" -eq "$cr" ]; then
		echo "VERDICT: invalid_control_changed -- the cat2 control $CTRL returned $CTRLDW, i.e. B == R, but b678 measured B != R for this program in two boots and b679 does not touch the cat2 path. The instrument moved, so the cat1 reading below is not comparable with b678's"
		exit 1
	fi
fi

# ------------------------------------------------------- 11. the discriminator
rec=$(printf '%s\n' "$JOINED" | awk -v p="$DISC" '$1 == "OK" && $2 == p { print $3, $4, $5, $6; exit }')
set -- $rec
distinct="$2"; dw="$4"
n=$((dw))
b=$(( n & 0xff )); g=$(( (n >> 8) & 0xff )); r=$(( (n >> 16) & 0xff ))

if [ "$DCAT" = "1" ]; then
	P="pass_cat1_regid_honoured"; N="negative_cat1_regid_ignored"
	DG="invalid_cat1_degenerate";  SG="invalid_cat1_saturated_pair"
	SA="invalid_cat1_saturated_all"
	V="pass_cat1_varying"
	WHAT="cat1 mov"
else
	P="pass_regid_honoured"; N="negative_regid_ignored"
	DG="invalid_degenerate";  SG="invalid_saturated"
	SA="invalid_saturated"
	V="pass_varying"
	WHAT="cat2 mul"
fi

if [ "$distinct" -gt 1 ]; then
	line=$(grep -a ': surface histogram:' "$L" | awk -v s="$(( $(printf '%s\n' "$JOINED" | awk -v p="$DISC" '$1=="OK"&&$2==p{print $3; exit}') ))" 'index($0, " seq " s " ") > 0' | head -1)
	pairs=$(printf '%s\n' "$line" | sed -n 's/.*r0 \(0x[0-9a-f]*\) \(0x[0-9a-f]*\) \(0x[0-9a-f]*\) rm \(0x[0-9a-f]*\) \(0x[0-9a-f]*\) \(0x[0-9a-f]*\).*/\1 \2 \3 \4 \5 \6/p')
	bad=0
	for v in $pairs; do
		nn=$((v))
		bb=$(( nn & 0xff )); rr=$(( (nn >> 16) & 0xff ))
		[ "$bb" = "$rr" ] || bad=$((bad + 1))
	done
	if [ "$bad" -ne 0 ]; then
		echo "VERDICT: invalid_varying_unpaired -- $DISC's output varies across the box ($distinct distinct) but B and R differ at $bad of the six sampled positions, so the two reads of r1 are NOT the same value and the source-field question cannot be read from this output"
		exit 1
	fi
	echo "VERDICT: $V -- $DISC ($WHAT) varies across the box ($distinct distinct dwords) with B == R at all six sampled positions, so the source field is honoured AND a value varies per fragment. Which value that is, is b680/b681's question; this boot establishes only that the instrument can address the file"
	exit 0
fi

if [ "$b" -eq 0 ] && [ "$g" -eq 0 ] && [ "$r" -eq 0 ]; then
	echo "VERDICT: $DG -- $DISC returned $dw, i.e. all three probed registers read ZERO, so B == R proves nothing (every register is equal) and the source-field question is not answered"
	exit 1
fi
if [ "$b" -eq 255 ] && [ "$g" -eq 255 ] && [ "$r" -eq 255 ]; then
	echo "VERDICT: $SA -- $DISC returned $dw, i.e. all three channels saturated to 0xff, so distinct values may have collapsed into one byte and B == R cannot distinguish 'same register' from 'both clipped'"
	exit 1
fi
# b679 -- the ambiguity a bit copy introduces, named exactly. B == R == 0xff is
# the same observation whether r1 >= 1.0 (honoured) or slot1 and slot3 are both
# >= 1.0 (ignored), so it refuses. B == 0xff with R != 0xff is NOT refused:
# honoured forces B == R, so that combination can only be the ignored path.
if [ "$DCAT" = "1" ] && [ "$b" -eq 255 ] && [ "$r" -eq 255 ]; then
	echo "VERDICT: $SG -- $DISC returned $dw: B == R == 0xff. Under 'the field is honoured' that is r1 >= 1.0; under 'the field is ignored' it is slot1 and slot3 both >= 1.0. The equality cannot separate those two, so this boot refuses rather than reporting the answer it was looking for"
	exit 1
fi
if [ "$DCAT" = "1" ]; then
	# 12. did the cat1 instruction execute at all?
	# A bit copy of a value the control program puts at ~311 must land at 0xff
	# somewhere. If nothing is 0xff, the mov did not run and the dword is stale
	# -- which would otherwise read exactly like "the field is ignored".
	if [ "$CTRLR" -eq 0 ]; then
		echo "VERDICT: invalid_premise_no_large_slot -- the control $CTRL returned $CTRLDW, i.e. the third slot is 0x00 in this draw, so this boot has no large value to prove the mov executed with and the no-op test cannot run"
		exit 1
	fi
	if [ "$b" -ne 255 ] && [ "$g" -ne 255 ] && [ "$r" -ne 255 ]; then
		echo "VERDICT: invalid_mov_noop -- $DISC returned $dw and no channel is 0xff, but the control $CTRL in the same boot puts the third slot at 0x$(printf '%02x' "$CTRLR") (about 311 unscaled). A mov that executed must have copied it to one of the three channels, so the cat1 instruction did not execute and this dword is stale -- not a reading about the source field"
		exit 1
	fi
fi
if [ "$b" -eq "$r" ] && [ "$g" -ne "$b" ]; then
	echo "VERDICT: $P -- $DISC ($WHAT) returned $dw: B == R (0x$(printf '%02x' "$b"), r1 read twice) and G != B (0x$(printf '%02x' "$g"), r3), in one draw with one instruction, so the source field SELECTS the register on this path. The cat2 control $CTRL in the same boot still reports B != R, so the two paths differ and the register file is addressable"
	exit 0
fi
if [ "$b" -ne "$r" ]; then
	if [ "$DCAT" = "1" ]; then
		echo "VERDICT: $N -- $DISC returned $dw: B = 0x$(printf '%02x' "$b") and R = 0x$(printf '%02x' "$r") differ, but both read r1 through cat1, so cat1's source field is IGNORED as well. The fault is therefore NOT in the encoding: two different source fields in two different instruction categories both read by slot, which points at how the program is installed or at what feeds the fragment stage, and no operand change can reach it"
	else
		echo "VERDICT: $N -- $DISC returned $dw: B = 0x$(printf '%02x' "$b") and R = 0x$(printf '%02x' "$r") differ, but both read r1, so the SRC1 regid is IGNORED and the fragment stage reads registers by SLOT. Every scan reading in this project describes a register it does not name, and the 'not in any probed GPR' conclusion must be withdrawn"
	fi
	exit 0
fi
echo "VERDICT: $DG -- $DISC returned $dw, i.e. B == G == R with a non-zero value, so the three probed registers are equal in this draw and B == R cannot separate 'same register' from 'three equal registers'"
exit 1
