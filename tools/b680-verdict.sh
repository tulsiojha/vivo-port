#!/bin/bash
# b680 verdict -- IS THE SECOND VALUE IN THE BOX PLACED, OR IS THERE NO SECOND VALUE?
#
#   tools/b680-verdict.sh [TAG]        (default b680, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS.
#
# WHY THIS IS A SEPARATE SCRIPT AND NOT A FLAG ON b679's. b679 asked whether
# cat1's source field selects a register, and its tokens are named for that
# question. b680 asks something else: b679's boxes were `4 distinct` where every
# b678 box was `1 distinct`, with 163 of 4096 fragments at a value of 1242 or
# more, and nothing in that capture says WHERE those 163 fragments are. A count
# is not a shape. Reusing b679's tokens would mean reporting an answer to a
# question this image does not ask.
#
# WHAT b680 CHANGES, AND WHAT IT THEREFORE CAN AND CANNOT SAY.
#
#   the cycle goes back to b678's, entry for entry (fo6/fo7/fo8/fo11);
#   fo12 is in the table but unselected -- a program that runs is a program
#   whose arm moves;
#   the histogram prints, per slot, the bounding box of the fragments that
#   carry that value.
#
# So the reading is:
#
#   every box `1 distinct`         -> the bimodality came from the cycle/arm.
#                                     The value is a property of the draw, not
#                                     of the fragment, and §7.226 stands.
#   a second slot inside a proper  -> the value has a place. A row band means it
#   sub-rectangle                     depends on y, a column band on x, a
#                                     corner on both.
#   a second slot spanning the     -> the value is everywhere or scattered, and
#   whole box                         a bounding box cannot place a scatter.
#                                     That is a refusal to answer, not an
#                                     answer, and it says the next measurement
#                                     needs a per-row histogram.
#
# THE GATE IS THE MARKER BYTE AND THE JOIN IS (seq, target, box). Both are
# b678/b679 lessons kept: 0xb0 is registered now, so a program cannot silently
# stop being measured, and the sequence number alone is not a key because one
# boot holds histograms for more than one target address.

set -u

TAG="${1:-b680}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b680"

if ! READS=$(python3 "$IR3" reads 2>/dev/null); then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py could not be run, so the expected register encodings do not exist and nothing here can be checked"
	exit 2
fi
if [ ! -f "$L" ]; then
	echo "VERDICT: invalid_no_log -- $L does not exist"
	exit 2
fi

# ---------------------------------------------------------------- 1. identity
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
if [ "$BUILD" != "$WANT" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture identifies itself as $BUILD and this script judges $WANT only. $WANT's tokens describe $WANT's question, and a $BUILD capture does not contain that question's measurement"
	exit 1
fi

CYCLE=$(python3 "$IR3" cycle "$BUILD")
SUBJ=$(python3 "$IR3" subjects "$BUILD")

# ----------------------------------------------------------------- 2. closure
if ! { grep -aq '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null ||
       grep -aq '=== captured ' "$L" ||
       grep -aq '=== captured ' "out/${TAG}-run.log" 2>/dev/null ||
       grep -aq '=== captured ' "out/${TAG}-run.out" 2>/dev/null; }; then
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

REFUSED=$(grep -ac 'REFUSED by drawSurface' "$L")
REFUSED=${REFUSED:-0}
if [ "$REFUSED" -gt 0 ]; then
	echo "VERDICT: gpu_band_refused -- $REFUSED of $NBAND band attempts were refused by drawSurface, i.e. the control draw did not retire and the surface was never submitted. The pipe was hung, so this boot measured a machine state that is not the one it set out to measure and nothing in it can be read as a value"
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
BADENC=""
BADCAT=""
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
	gcat=$(printf '%s\n' "$line" | sed -n 's/.* cat \([0-9]\)\([0-9]\)\([0-9]\) .*/\1 \2 \3/p')
	if [ -n "$gcat" ]; then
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
	echo "VERDICT: invalid_category_encoding -- the draw named a program of one instruction category and the words in the page are of another:$BADCAT . The register fields can be right while the category is wrong, so this boot measured a different instruction from the one it names"
	exit 1
fi
if [ "$NENC" -eq 0 ]; then
	echo "VERDICT: partial_no_encoding_evidence -- the band ran but no 'b674 BAND ... -> B r? G r? R r?' line exists, so the words that ran cannot be tied to the registers they name"
	exit 1
fi

# ------------------------------------- 7. the box, the join and the bbox
#
# THE RECORD IS TWO MESSAGES, BECAUSE THE CONSOLE TRUNCATES AT 255.
#
# osfmk/console/serial_protos.h sets SERIAL_CONS_BUF_SIZE to 256 and drops every
# character past it with no marker and no newline. The b680 capture proves it:
# the histogram line arrived 426 characters long, ended mid-word, and the bbox
# -- the whole measurement -- was gone. A line that has been silently losing its
# tail since b626 turned a truncation into a missing measurement the moment 106
# characters were added to it.
#
#   hist: seq | distinct | seen | pairs | other | box | tgt | mark
#   bbox: seq | "0xdw/count/rA-B/cC-D" x4
#
# joined on the sequence number, which both messages carry.
HIST=$(grep -a ': surface histogram:' "$L" | sed -n 's/.*: [a-z]* histogram: \([0-9]*\) distinct in \([0-9]*\) changed -- \(.*\) other \([0-9]*\) seq \([0-9]*\) box \([0-9]*\) tgt \(0x[0-9a-f]*\) mark \([0-9]*\)$/\5|\1|\2|\3|\4|\6|\7|\8/p' | sed 's/ x/:/g')
BBOX=$(grep -a 'bbox seq ' "$L" | sed -n 's/.*: [a-z]* bbox seq \([0-9]*\) -- \(.*\)$/\1|\2/p')

NHISTRAW=$(grep -ac ': surface histogram:' "$L")
NHISTRAW=${NHISTRAW:-0}
if [ "$NHISTRAW" -eq 0 ]; then
	echo "VERDICT: partial_no_histogram -- the capture contains no 'surface histogram:' line at all, so nothing was measured; a missing histogram is not a constant reading"
	exit 1
fi

# AN IMAGE THAT PRINTS NO `bbox` MESSAGE IS NOT THIS IMAGE. The field is the
# whole point of b680: without it the capture is a b678 box count with a
# different identity line, and reading a shape out of it would be inventing one.
#
# The test is on the SHAPE the parse leaves behind, not on the word `bbox`,
# because the word is consumed by the parse. A message that has the word and not
# the shape is not a measurement either.
if [ -z "$HIST" ]; then
	echo "VERDICT: invalid_no_bbox -- $NHISTRAW histogram line(s) exist but none has the shape this build prints (distinct/changed/other/seq/box/tgt/mark), so either the image predates b680's split or the line was truncated before its last field"
	exit 1
fi
if [ -z "$BBOX" ] ||
   ! printf '%s\n' "$BBOX" | grep -q '/r[0-9]*-[0-9]*/c[0-9]*-[0-9]*'; then
	echo "VERDICT: invalid_no_bbox -- $NHISTRAW histogram line(s) exist and parse, but no 'bbox seq' message carries a parsable bounding box, so this image predates b680's measurement and cannot say where any value is. A count is not a shape, and the question this boot exists to answer was not measured"
	exit 1
fi

box_values() {   # $1 = hist record -> "dword:count"
	printf '%s\n' "$1" | cut -d'|' -f4 | tr ' ' '\n' | awk -F: 'NF == 2 && $1 != "" && $2 + 0 > 0'
}

# bbox_of SEQ -> one line per populated slot: "0xdw count r0 r1 c0 c1"
bbox_of() {
	printf '%s\n' "$BBOX" | awk -F'|' -v s="$1" '$1 == s { print $2; exit }' |
	    tr ' ' '\n' |
	    sed -n 's|^0x\([0-9a-f]*\)/\([0-9]*\)/r\([0-9]*\)-\([0-9]*\)/c\([0-9]*\)-\([0-9]*\)$|0x\1 \2 \3 \4 \5 \6|p' |
	    awk '$2 + 0 > 0'
}

hist_lookup() {  # $1 = seq, $2 = tgt
	printf '%s\n' "$HIST" | awk -F'|' -v s="$1" -v t="$2" '$1 == s && $7 == t && $6 == 64 { print; exit }'
}

BANDS=$(printf '%s\n' "$BAND" | sed -n 's/.*phys \(0x[0-9a-f]*\) landed \([0-9]*\) changed \([0-9]*\)\/[0-9]* .*seq \([0-9]*\)\.\.\([0-9]*\) prog ca_uber_fragment_lp0_cp0_\([a-z0-9]*\).*/\4 \5 \6 \2 \3 \1/p')

JOINED=""
while IFS=' ' read -r s0 s1 prog landed changed phys; do
	[ -z "${prog:-}" ] && continue
	[ "$landed" = "4" ] || continue
	want=$((s1 - 1))
	rec=$(hist_lookup "$want" "$phys")
	if [ -z "$rec" ]; then
		JOINED="$JOINED
MISSING $prog $want $phys"
		continue
	fi
	JOINED="$JOINED
OK $prog $want $phys"
done <<EOF
$BANDS
EOF

# EVERY SUBJECT MUST BELONG TO A BAND DRAW.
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
while IFS='|' read -r seq distinct seen pairs other box tgt mark; do
	[ -z "$seq" ] && continue
	found=0
	while IFS=' ' read -r s0 s1 prog landed changed phys; do
		[ -z "${prog:-}" ] && continue
		if [ "$seq" -eq $((s1 - 1)) ] && [ "$landed" = "4" ] && [ "$tgt" = "$phys" ]; then
			found=1
		fi
	done <<EOF2
$BANDS
EOF2
	if [ "$found" -eq 0 ]; then
		while IFS=: read -r dw c; do
			[ -z "$dw" ] && continue
			if is_subject "$dw"; then
				ORPH="$ORPH $seq($dw)"
			fi
		done <<EOF3
$(box_values "$seq|0|0|$pairs|0|$box|$tgt|$mark")
EOF3
	fi
done <<EOF5
$HIST
EOF5
if [ -n "$ORPH" ]; then
	echo "VERDICT: invalid_misattributed -- surface histogram(s)$ORPH carry a diagnostic program's marker yet belong to no band draw's surface submission, so a measured dword that looks like a subject cannot be attributed to the draw that produced it"
	exit 1
fi

# ------------------------------------------------------- 8. content vs. marker
BADVAL=""
MK=""
for name in $CYCLE; do
	line=$(printf '%s\n' "$JOINED" | awk -v p="$name" '$1 == "OK" && $2 == p { print $3, $4; exit }')
	[ -z "$line" ] && continue
	set -- $line
	rec=$(hist_lookup "$1" "$2")
	[ -z "$rec" ] && continue
	wantmark=$(printf '%s\n' "$READS" | awk -v p="$name" '$1 == p { print $2 }')
	bad=0
	dom=0
	domc=0
	while IFS=: read -r dw c; do
		[ -z "$dw" ] && continue
		if [ "$(( (dw >> 24) & 0xff ))" != "$((wantmark))" ]; then
			bad=1
		fi
		if [ "$c" -gt "$domc" ]; then
			domc=$c
			dom=$(( (dw >> 24) & 0xff ))
		fi
	done <<EOF
$(box_values "$rec")
EOF
	if [ "$bad" -ne 0 ]; then
		BADVAL="$BADVAL $name(expected marker $wantmark in every dword, box is '$(printf '%s' "$rec" | cut -d'|' -f4)')"
	fi
	MK="$MK$dom $name
"
done
DUP=$(printf '%s' "$MK" | awk 'NF == 2 { if ($1 in owner && owner[$1] != $2) { printf " 0x%02x(%s/%s)", $1, owner[$1], $2 } owner[$1] = $2 }')
if [ -n "$DUP" ]; then
	echo "VERDICT: invalid_duplicate_marker -- two different programs produced the same marker byte:$DUP . Attribution is by marker, so a shared marker makes both readings unattributable"
	exit 1
fi
if [ -n "$BADVAL" ]; then
	echo "VERDICT: invalid_wrong_value -- a joined box carries a different program's marker:$BADVAL . The page did not hold the program the draw named, so this boot describes another program"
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

# ------------------------------------------------- 10. the shape of the box
#
# EVERY joined draw is classified, and the verdict is the aggregate OVER
# PROGRAMS, not over draws. Different programs may legitimately differ -- fo6
# reads r1,r2,r3 and fo11 reads r1,r3,r1 -- so "fo6 is flat and fo11 is not" is
# not an inconsistency. What WOULD be an inconsistency is one program flat in
# one draw and not in another: the box would then not be a property of the
# program at all, and nothing here could say what the shape belongs to.
#
# The box extent is 0..box-1 in both axes, so "the second value spans the whole
# box" is a statement about the bbox, not about the count: 163 fragments can
# span the whole box and be scattered through it.
SHAPES=""
DETAIL=""
while IFS=' ' read -r tag prog seq phys; do
	[ "$tag" = "OK" ] || continue
	rec=$(hist_lookup "$seq" "$phys")
	[ -z "$rec" ] && continue
	bx=$(printf '%s' "$rec" | cut -d'|' -f6)
	last=$(( bx - 1 ))
	n=$(bbox_of "$seq" | grep -c .)
	if [ "$n" -le 1 ]; then
		SHAPES="$SHAPES
$prog flat"
		continue
	fi
	# the second slot: the next-highest-count value after the modal one
	line=$(bbox_of "$seq" | sort -k2 -nr | awk 'NR == 2')
	set -- $line
	dw=$1; cnt=$2; r0=$3; r1=$4; c0=$5; c1=$6
	if [ "$r0" -eq 0 ] && [ "$r1" -eq "$last" ] && [ "$c0" -eq 0 ] && [ "$c1" -eq "$last" ]; then
		SHAPES="$SHAPES
$prog unplaced"
		DETAIL="$DETAIL $prog(0x$dw x$cnt spans r0-$last c0-$last)"
	else
		if [ "$r0" -eq 0 ] && [ "$r1" -eq "$last" ]; then
			shape="column band c$c0-$c1"
		elif [ "$c0" -eq 0 ] && [ "$c1" -eq "$last" ]; then
			shape="row band r$r0-$r1"
		else
			shape="block r$r0-$r1 c$c0-$c1"
		fi
		SHAPES="$SHAPES
$prog placed"
		DETAIL="$DETAIL $prog(0x$dw x$cnt $shape)"
	fi
done <<EOF
$JOINED
EOF

NBOX=$(printf '%s\n' "$SHAPES" | grep -c '[a-z]')
NBOX=${NBOX:-0}
if [ "$NBOX" -eq 0 ]; then
	echo "VERDICT: partial_no_histogram -- none of the joined draws produced a parsable bbox, so no box shape was measured"
	exit 1
fi
NFLAT=$(printf '%s\n' "$SHAPES" | awk '$2 == "flat"' | grep -c .)
NPLACED=$(printf '%s\n' "$SHAPES" | awk '$2 == "placed"' | grep -c .)
NUNPL=$(printf '%s\n' "$SHAPES" | awk '$2 == "unplaced"' | grep -c .)
INCONS=$(printf '%s\n' "$SHAPES" | awk 'NF == 2 { if ($2 == "flat") f[$1] = 1; else v[$1] = 1 } END { for (p in f) if (p in v) printf " %s", p }')

if [ -n "$INCONS" ]; then
	echo "VERDICT: partial_box_inconsistent -- these programs are flat in one draw and not in another:$INCONS . The box is then not a property of the program, so this boot cannot say what the shape belongs to and the shape it measured describes a draw rather than a fragment"
	exit 1
fi
if [ "$NPLACED" -gt 0 ]; then
	echo "VERDICT: pass_box_region -- $NPLACED of $NBOX joined boxes carry a second value inside a PROPER sub-rectangle:$DETAIL . The value has a place, so it is a function of the fragment's position and not of the draw, and the axis of that sub-rectangle names which coordinate it is$([ "$NUNPL" -gt 0 ] && echo "; note that $NUNPL other box(es) had a second value spanning the whole box, so that value alone would not have been placeable")"
	exit 0
fi
if [ "$NUNPL" -gt 0 ]; then
	echo "VERDICT: partial_box_uninformative -- $NUNPL of $NBOX boxes carry a second value that spans the whole box:$DETAIL . A bounding box cannot place a scatter, so this is a refusal to answer and not an answer: the next measurement needs a per-row histogram, because the second value is either everywhere or spread through the box and those are different findings"
	exit 1
fi
echo "VERDICT: pass_box_flat -- every one of the $NBOX joined boxes is a single distinct dword. b679's 163-fragment sub-population is gone with b678's cycle restored, so the bimodality was a property of the cycle/arm and not of the fragment: §7.226's 'the coordinate arrives as the target centre, not per fragment' stands, and the fragment coordinate is not visible in this register"
exit 0
