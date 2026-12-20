#!/bin/bash
# b695 verdict -- DOES THE SP READ THE FRAGMENT COORDINATE ONCE THE REGISTER
#                 FOOTPRINT IS fd3's VALUE (VS 2, FS 4)?
#
#   tools/b695-verdict.sh [TAG]        (default b695, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS.
#
# WHY THIS IS A SEPARATE SCRIPT AND NOT A FLAG ON b685's. b695 runs b684's
# exact stream -- same cycle (fo6/fo7/fo8/fo11), same hlsq1 0x02040100
# (FRAGCOORD XY -> r1.x), same clip 0x018b0000, same hlsq3 0x3f3f3f3f, same
# geometry and viewport -- and changes ONE thing: SP_VS_CTRL_REG0 and
# SP_FS_CTRL_REG0 now carry fd3's FULLREGFOOTPRINT (VS 2, FS 4) instead of the
# `1` every bind since b343 wrote (docs/11 7.262).
#
#   vsfp 1 -> 2   the VS reads r0 and r1 (kIr3FetchVertex reads r1)
#   fsfp 1 -> 4   fo6/fo11 read r0..r3
#   HALFREGFOOTPRINT stays 1 (no half register is used)
#
# fo7/fo8 read r4..r9, outside a 4-register footprint: they run unchanged and
# are NOT JUDGED (their boxes are listed, never classified).
#
# So the reading:
#
#   fo6's B slot becomes a           -> pass_fragcoord_ramp. The SP now gives
#   column ramp over the 64-px          the thread the registers the program
#   window (~13 distinct values)        reads; the coordinate arrives in r1.x.
#   a second value spanning the      -> partial_fragcoord_unplaced. REFUSE to
#   whole box                           place it.
#   the same program flat in one     -> partial_fragcoord_inconsistent. REFUSE.
#   draw and not another
#   flat, every dword equal to       -> pass_fragcoord_flat_b684. The footprint
#   b684's measured baseline            is not the gate either; the stream is
#   (A=marker, B=G=R=0x40)              byte-equivalent to b684 and reads so.
#   flat, a different dword          -> pass_fragcoord_flat_moved. The fields
#                                       were honoured (a value changed) but it
#                                       is still constant over the box.
#
# THE WITNESS IS THE PRECONDITION. A b695 image whose stream did not carry the
# footprint would produce a capture that reads exactly like b684's, so the
# witness line must be present AND carry the values tools/ir3.py derives
# (`ir3.py ij b695`, `ir3.py hlsq1 b695`, `ir3.py fp b695`). A boot that did
# not carry the change is refused (`invalid_footprint_not_carried`), never
# read as `pass_fragcoord_flat_b684`.
#
# THE IDENTITY. The one-shot line (`b695 FOOTPRINT -- ...`, printed once per
# boot) and the per-draw witness (`b695 FOOTPRINT band ...`) both carry the
# identity string, so the identity scan finds the image even when the one-shot
# line fell out of the ramoops ring's retained tail (b684's lesson). The
# witness values are checked against ir3.py's constants, so it identifies the
# image at least as strongly as the one-shot line.

set -u

TAG="${1:-b695}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b695"

if ! READS=$(python3 "$IR3" reads 2>/dev/null); then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py could not be run, so the expected register encodings do not exist and nothing here can be checked"
	exit 2
fi
if [ ! -f "$L" ]; then
	echo "VERDICT: invalid_no_log -- $L does not exist"
	exit 2
fi

# --------------------------------------------------- 0. closure, BEFORE identity
#
# AN EMPTY CAPTURE IS NOT A WRONG IMAGE (b633 rule): the size and the
# `=== captured` marker are checked BEFORE the build identity.
SZ=$(wc -c < "$L" 2>/dev/null || echo 0)
SZ=${SZ:-0}
if [ "$SZ" -lt 64 ]; then
	echo "VERDICT: gpu_no_capture -- $L is $SZ bytes: nothing was captured (no console replayed, or the capture never arrived), so there is no boot to read and no image to identify"
	exit 1
fi
if ! { grep -aq '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null ||
       grep -aq '=== captured ' "$L" ||
       grep -aq '=== captured ' "out/${TAG}-run.log" 2>/dev/null ||
       grep -aq '=== captured ' "out/${TAG}-run.out" 2>/dev/null; }; then
	echo "VERDICT: gpu_no_capture -- no '=== captured' in the cycle log, the cycle out or the run log, so the capture was cut short and its last lines are not its last draws"
	exit 1
fi

# ---------------------------------------------------------------- 1. identity
#
# THE NEWEST IDENTITY THE CAPTURE CARRIES IS ITS OWN (a build may print its
# predecessor's identity line too). The table is ordered oldest to newest, so
# the LAST match is the image's own identity.
BUILD=""
while IFS='|' read -r tag ident; do
	[ -z "${tag:-}" ] && continue
	if grep -aqF "$ident" "$L"; then
		BUILD="$tag"
	fi
done <<EOF
$(python3 "$IR3" builds)
EOF
if [ -z "$BUILD" ] && grep -aq 'b695 FOOTPRINT' "$L"; then
	# the per-draw witness carries the image's identity (see the header)
	BUILD="$WANT"
fi
if [ -z "$BUILD" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture carries no build identity line that tools/ir3.py knows and no b695 FOOTPRINT line, so no program table applies to it and its draws cannot be named"
	exit 1
fi
if [ "$BUILD" != "$WANT" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture identifies itself as $BUILD and this script judges $WANT only. $WANT's tokens describe $WANT's question, and a $BUILD capture does not contain that question's measurement"
	exit 1
fi

CYCLE=$(python3 "$IR3" cycle "$BUILD")
# b695: fo7/fo8 read r4..r9, outside a 4-register footprint -- they run and
# are listed, never judged.
JUDGED="fo6 fo11"
SUBJ=$(python3 "$IR3" subjects "$BUILD")
IJ=$(python3 "$IR3" ij "$BUILD" 2>/dev/null)
if [ -z "$IJ" ]; then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py has no clip/hlsq3 values for $BUILD, so the witness line cannot be checked against the image's own constants"
	exit 2
fi
WH1=$(python3 "$IR3" hlsq1 "$BUILD" 2>/dev/null)
if [ -z "$WH1" ]; then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py has no hlsq1 value for $BUILD, so the FRAGCOORD destination cannot be checked against the image's own constants"
	exit 2
fi
WFP=$(python3 "$IR3" fp "$BUILD" 2>/dev/null)
if [ -z "$WFP" ]; then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py has no fp value for $BUILD, so the register footprint cannot be checked against the image's own constants"
	exit 2
fi
WFSP=$(printf '%s\n' "$WFP" | awk '{print $1}')
WVFP=$(printf '%s\n' "$WFP" | awk '{print $2}')
WCLIP=$(printf '%s\n' "$IJ" | awk '{print $1}')
WH3=$(printf '%s\n' "$IJ" | awk '{print $2}')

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

# ------------------------------------- 6. the FOOTPRINT witness, the precondition
#
# The line the driver prints on every band draw, from the band's own stream,
# carrying the three coordinate values AND the two footprint values the bind
# wrote:
#
#   OP2 GPU8916 F4b-2d: b695 FOOTPRINT band WxH hlsq1 0x........ XY 4->r1.x
#                       ZW 2->r0.z clip 0x........ hlsq3 0x........ fsfp 4 vsfp 2
#
# Absent or unparsable  -> invalid_no_footprint_witness: nothing says the
#                          stream carried the change.
# Present, wrong coord  -> invalid_footprint_not_carried: the witness disagrees
#                          with the constants ir3.py derives.
# Present, wrong fp     -> invalid_footprint_not_carried: the footprint the
#                          bind wrote is not fd3's value for the program.
WLINE=$(grep -a 'b695 FOOTPRINT band ' "$L" | head -1)
if [ -z "$WLINE" ]; then
	echo "VERDICT: invalid_no_footprint_witness -- the capture carries the b695 identity but no 'b695 FOOTPRINT band WxH hlsq1 0x.. ... fsfp N vsfp M' witness line, so nothing says the band's stream carried the register footprint; a flat box from this boot would be a b684 reading under a b695 name"
	exit 1
fi
WV=$(printf '%s\n' "$WLINE" | sed -n 's/.*b695 FOOTPRINT band [0-9]*x[0-9]* hlsq1 \(0x[0-9a-f]*\) XY 4->r1\.x ZW 2->r0\.z clip \(0x[0-9a-f]*\) hlsq3 \(0x[0-9a-f]*\) fsfp \([0-9]*\) vsfp \([0-9]*\).*/\1 \2 \3 \4 \5/p')
if [ -z "$WV" ]; then
	echo "VERDICT: invalid_no_footprint_witness -- the b695 witness line is present but its hlsq1/clip/hlsq3/fsfp/vsfp fields do not parse, so the values the stream carried are not in the capture"
	exit 1
fi
set -- $WV
if [ "$1 $2 $3" != "$WH1 $WCLIP $WH3" ]; then
	echo "VERDICT: invalid_footprint_not_carried -- the witness line reports hlsq1/clip/hlsq3 = $1 $2 $3 but the image's own constants are $WH1 $WCLIP $WH3, so the stream did not carry b684's coordinate stream"
	exit 1
fi
if [ "$4 $5" != "$WFSP $WVFP" ]; then
	echo "VERDICT: invalid_footprint_not_carried -- the witness line reports fsfp/vsfp = $4/$5 but this build's footprint is $WFSP/$WVFP, so the SP was not told the program's register count and this boot cannot say anything about the footprint"
	exit 1
fi

# ------------------------------------------- 7. the encoding, from the log itself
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

# ------------------------------------- 8. the box, the join and the bbox
#
# THE RECORD IS TWO MESSAGES, BECAUSE THE CONSOLE TRUNCATES AT 255.
# (SERIAL_CONS_BUF_SIZE 256; b680's boot lost the tail with no marker.)
#
#   hist: seq | distinct | seen | pairs | other | box | tgt | mark
#   bbox: seq | "0xdw/count/rA-B/cC-D" x4
HIST=$(grep -a ': surface histogram:' "$L" | sed -n 's/.*: [a-z]* histogram: \([0-9]*\) distinct in \([0-9]*\) changed -- \(.*\) other \([0-9]*\) seq \([0-9]*\) box \([0-9]*\) tgt \(0x[0-9a-f]*\) mark \([0-9]*\)$/\5|\1|\2|\3|\4|\6|\7|\8/p' | sed 's/ x/:/g')
BBOX=$(grep -a 'bbox seq ' "$L" | sed -n 's/.*: [a-z]* bbox seq \([0-9]*\) -- \(.*\)$/\1|\2/p')

NHISTRAW=$(grep -ac ': surface histogram:' "$L")
NHISTRAW=${NHISTRAW:-0}
if [ "$NHISTRAW" -eq 0 ]; then
	echo "VERDICT: partial_no_histogram -- the capture contains no 'surface histogram:' line at all, so nothing was measured; a missing histogram is not a constant reading"
	exit 1
fi

if [ -z "$HIST" ]; then
	echo "VERDICT: invalid_no_bbox -- $NHISTRAW histogram line(s) exist but none has the shape this build prints (distinct/changed/other/seq/box/tgt/mark), so either the image predates the split or the line was truncated before its last field"
	exit 1
fi
if [ -z "$BBOX" ] ||
   ! printf '%s\n' "$BBOX" | grep -q '/r[0-9]*-[0-9]*/c[0-9]*-[0-9]*'; then
	echo "VERDICT: invalid_no_bbox -- $NHISTRAW histogram line(s) exist and parse, but no 'bbox seq' message carries a parsable bounding box, so this image predates the bbox measurement and cannot say where any value is. A count is not a shape, and the question this boot exists to answer was not measured"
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

# ------------------------------------------------------- 9. content vs. marker
BADVAL=""
MK=""
for name in $JUDGED; do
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

# ------------------------------------------------------------- 10. coverage
COV=""
for name in $JUDGED; do
	if ! printf '%s\n' "$JOINED" | awk -v p="$name" '$1 == "OK" && $2 == p { f = 1 } END { exit !f }'; then
		COV="$COV $name"
	fi
done
if [ -n "$COV" ]; then
	echo "VERDICT: partial_missing_program -- no attributed histogram for:$COV . The program ran but its measurement is missing, and a missing measurement is not a constant one"
	exit 1
fi

# ------------------------------------------------- 11. the shape of the box
#
# Same classifier as b683's, with b684's tokens. Every joined draw is
# classified and the verdict is the aggregate OVER PROGRAMS: different
# programs read different registers, so "fo6 ramps and fo7 is flat" is the
# predicted result and not an inconsistency. Only the SAME program disagreeing
# with itself is a fault.
SHAPES=""
DETAIL=""
while IFS=' ' read -r tag prog seq phys; do
	[ "$tag" = "OK" ] || continue
	case " $JUDGED " in *" $prog "*) ;; *) continue ;; esac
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
	# b695 -- A BOUNDING BOX IS NOT A BAND (the b695 capture's own defect).
	# The first pass of this classifier called any second value whose bbox
	# did not span the whole box "placed". The b695 capture showed why that
	# is wrong: 144 fragments of 0x404040ff have bbox r0-63 c0-62 (area
	# 4032) -- 3.6% of the box, a scatter whose extremes happen to be one
	# column short of the edge -- and the verdict read it as a column band.
	# A band is FILLED: count == area. A scatter is a refusal, not a pass.
	area=$(( (r1 - r0 + 1) * (c1 - c0 + 1) ))
	if [ "$r0" -eq 0 ] && [ "$r1" -eq "$last" ] && [ "$c0" -eq 0 ] && [ "$c1" -eq "$last" ]; then
		SHAPES="$SHAPES
$prog unplaced"
		DETAIL="$DETAIL $prog($dw x$cnt spans r0-$last c0-$last)"
	elif [ "$cnt" -ne "$area" ]; then
		SHAPES="$SHAPES
$prog unplaced"
		DETAIL="$DETAIL $prog($dw x$cnt bbox r$r0-$r1 c$c0-$c1 holds $area -- scatter, not a filled band)"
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
		DETAIL="$DETAIL $prog($dw x$cnt $shape)"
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
	echo "VERDICT: partial_fragcoord_inconsistent -- these programs are flat in one draw and not in another:$INCONS . The box is then not a property of the program, so this boot cannot say what the shape belongs to and the shape it measured describes a draw rather than a fragment"
	exit 1
fi
if [ "$NPLACED" -gt 0 ]; then
	echo "VERDICT: pass_fragcoord_ramp -- $NPLACED of $NBOX joined boxes carry a second value inside a PROPER sub-rectangle:$DETAIL . With fd3's register footprint (VS 2, FS 4) and HLSQ_CONTROL_1's FRAGCOORDXYREGID naming r1.x, the value now has a place: the fragment coordinate reaches the shader$([ "$NUNPL" -gt 0 ] && echo "; note that $NUNPL other box(es) had a second value spanning the whole box")"
	exit 0
fi
if [ "$NUNPL" -gt 0 ]; then
	echo "VERDICT: partial_fragcoord_unplaced -- $NUNPL of $NBOX boxes carry a second value that is not a filled rectangle (count != bounding-box area, or it spans the whole box):$DETAIL . A bounding box cannot place a scatter, so this is a refusal to answer and not an answer: the next measurement needs a per-row histogram"
	exit 1
fi

# ------------------------------------------------- 12. flat: b684 or moved?
#
#   the dword is b680's     -> pass_fragcoord_flat_unchanged: the destination
#   baseline (B=0, G=0,        is not the lever either; the coordinate does
#   R in {0x40,0x80})          not arrive in r1.x.
#   the dword MOVED         -> pass_fragcoord_flat_moved: a value changed
#                              (the fields were honoured) but it is still
#                              constant over the box.
#
# b680's measured baseline per program: A = the program's marker, G = 0,
# B = 0, R in {0x40, 0x80} (the per-draw flip b677/b680 recorded).
FLATVAL=""
FLATMOVED=""
while IFS=' ' read -r tag prog seq phys; do
	[ "$tag" = "OK" ] || continue
	case " $JUDGED " in *" $prog "*) ;; *) continue ;; esac
	rec=$(hist_lookup "$seq" "$phys")
	[ -z "$rec" ] && continue
	n=$(bbox_of "$seq" | grep -c .)
	[ "$n" -le 1 ] || continue
	dw=$(box_values "$rec" | head -1 | cut -d: -f1)
	[ -z "$dw" ] && continue
	mark=$(printf '%s\n' "$READS" | awk -v p="$prog" '$1 == p { print $2 }')
	v=$((dw))
	a=$(( (v >> 24) & 0xff ))
	r=$(( (v >> 16) & 0xff ))
	g=$(( (v >> 8) & 0xff ))
	b=$(( v & 0xff ))
	FLATVAL="$FLATVAL $prog=$dw"
	# b684's measured baseline (out/b684-cycle.log): 0x40404040 / 0x60404040 /
	# 0x70404040 / 0xa0404040 -- A = marker, B = G = R = 0x40.
	if [ "$a" -ne "$((mark))" ] || [ "$g" -ne 64 ] || [ "$b" -ne 64 ] ||
	   [ "$r" -ne 64 ]; then
		FLATMOVED="$FLATMOVED $prog=$dw(was marker $mark, B 0x40, G 0x40, R 0x40)"
	fi
done <<EOF
$JOINED
EOF

# every program outside the judged set is listed, never classified
NOTJ=""
for name in $CYCLE; do
	case " $JUDGED " in *" $name "*) ;; *) NOTJ="$NOTJ $name" ;; esac
done
[ -n "$NOTJ" ] && echo "NOT JUDGED:$NOTJ (outside the 4-register footprint; run in the cycle, not classified)"

if [ -n "$FLATMOVED" ]; then
	echo "VERDICT: pass_fragcoord_flat_moved -- every one of the $NBOX judged boxes is a single distinct dword, but the value MOVED from b684's baseline:$FLATMOVED . The footprint was written yet the value is still constant over the box, so the register footprint is not the lever either"
	exit 0
fi
echo "VERDICT: pass_fragcoord_flat_b684 -- every one of the $NBOX judged boxes is a single distinct dword equal to b684's measured baseline ($FLATVAL): with fd3's register footprint (VS 2, FS 4) the coordinate still does not arrive -- the footprint is not the gate either"
exit 0
