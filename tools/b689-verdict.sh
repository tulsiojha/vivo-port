#!/bin/bash
# b689 verdict -- DOES A SCISSORED CONSTANT-UV DRAW PLACE ITS TEXEL IN ITS OWN COLUMNS?
#
#   tools/b689-verdict.sh [TAG]        (default b689, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS.
#
# WHY THIS IS A SEPARATE SCRIPT AND NOT A FLAG ON b688's. b688 proved the
# band's UV selects the texel on the client's surface (three UVs, three
# texels, two of them driver-only markers). b689 asks the placement question:
# four constant-UV band draws, each confined by the screen scissor to its own
# 16-column strip of the 64x64 measurement box, each sampling a known texel:
#
#   strip 0  cols  0..15  texel (0,512)    0x40404040  the surface's own dword
#   strip 1  cols 16..31  texel (300,1477) 0x5a5a5a5a  b688 marker 1
#   strip 2  cols 32..47  texel (300,2042) 0xa5a5a5a5  b688 marker 2
#   strip 3  cols 48..63  texel (600,512)  0xc3c3c3c3  b689 marker 3
#
# The band fills its rows with the sentinel before every draw, so each draw's
# own histogram is read: it must show ONE distinct dword (the strip's texel)
# in exactly 1024 changed fragments (16 cols x 64 rows), whose bounding box
# is r0-63 / c=16*strip..16*strip+15. A draw that painted all 4096 fragments
# was not clipped (strip_unclipped); a draw whose value is not its strip's
# texel is strip_wrong; strip 3 sampling strip 0's row and returning strip 0's
# dword would say u does not select the column (strip_u_ignored).
#
# THE WITNESS IS THE PRECONDITION. The per-draw witness line must carry the
# two instruction dwords `tools/ir3.py samtex b689` prints, the program name
# fo1, a surface address equal to the draw's target, a strip index in 0..3,
# scx = 16*strip, scw = 16, and the strip's own texel and prediction. The
# identity string is folded into that same line (b684's lesson).

set -u

TAG="${1:-b689}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b689"

if ! READS=$(python3 "$IR3" reads 2>/dev/null); then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py could not be run, so the expected encodings do not exist and nothing here can be checked"
	exit 2
fi
if [ ! -f "$L" ]; then
	echo "VERDICT: invalid_no_log -- $L does not exist"
	exit 2
fi

# --------------------------------------------------- 0. closure, BEFORE identity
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
BUILD=""
while IFS='|' read -r tag ident; do
	[ -z "${tag:-}" ] && continue
	if grep -aqF "$ident" "$L"; then
		BUILD="$tag"
	fi
done <<EOF
$(python3 "$IR3" builds)
EOF
if [ -z "$BUILD" ] && grep -aq 'b689 STRIPRAMP band ' "$L"; then
	BUILD="$WANT"
fi
if [ -z "$BUILD" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture carries no build identity line that tools/ir3.py knows and no b689 per-draw witness line, so no program table applies to it and its draws cannot be named"
	exit 1
fi
if [ "$BUILD" != "$WANT" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture identifies itself as $BUILD and this script judges $WANT only. $WANT's tokens describe $WANT's question, and a $BUILD capture does not contain that question's measurement"
	exit 1
fi

CYCLE=$(python3 "$IR3" cycle "$BUILD")
SAMTEX=$(python3 "$IR3" samtex "$BUILD" 2>/dev/null)
if [ -z "$SAMTEX" ]; then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py has no sampler words for $BUILD, so the witness line cannot be checked against the image's own constants"
	exit 2
fi
WOP1=$(printf '%s\n' "$SAMTEX" | awk '{print $1}')
WOP2=$(printf '%s\n' "$SAMTEX" | awk '{print $2}')

# ------------------------------------------------------------- 2. the fences
RET=$(grep -a 'control:' "$L" | grep -ac 'fences 4/4')
RET=${RET:-0}
if [ "$RET" -eq 0 ]; then
	echo "VERDICT: gpu_no_retire -- 0 control draws reported 'fences 4/4', so the CP never walked past a submission and nothing was measured"
	exit 1
fi

# --------------------------------------------------------- 3. the band exists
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
LANDED=$(printf '%s\n' "$BAND" | grep -ac 'landed 4')
LANDED=${LANDED:-0}
if [ "$LANDED" -lt "$NBAND" ]; then
	echo "VERDICT: gpu_geometry_regressed -- $NBAND band draws reported but only $LANDED retired 'landed 4'; geometry is the closed stage and a boot that lost it cannot be read"
	exit 1
fi

# ------------------------------------- 4. the sampler witness, the precondition
#
#   OP2 GPU8916 F4b-2b: b689 STRIPRAMP band WxH prog <name> op 0x........
#       0x........ surf 0x........ strip K scx X scw W texel TX,TY
#       uv 0x........ 0x........ pred 0x........
#
# One per band draw, in draw order, printed before the draw and before its
# b587 M3 line.
WRAW=$(grep -a 'b689 STRIPRAMP band ' "$L")
NWIT=$(printf '%s\n' "$WRAW" | grep -c . )
NWIT=${NWIT:-0}
if [ "$NWIT" -eq 0 ]; then
	echo "VERDICT: invalid_no_sampler_witness -- the capture carries the b689 identity but no 'b689 STRIPRAMP band ...' witness line, so nothing says the band's stream ran fo1 (kIr3SamTex) against the client's surface; a box from this boot would be some other program's output under a b689 name"
	exit 1
fi
#  band fields: WxH name op1 op2 surf strip scx scw texel uvU uvV pred
WIT=$(printf '%s\n' "$WRAW" | sed -n 's/.*\(b689 STRIPRAMP band .* pred 0x[0-9a-f]*\).*/\1/p' |
    awk '{print $4, $6, $8, $9, $11, $13, $15, $17, $19, $21, $22, $24}')
if [ -z "$WIT" ] || [ "$(printf '%s\n' "$WIT" | grep -c . )" -ne "$NWIT" ]; then
	echo "VERDICT: invalid_no_sampler_witness -- $NWIT witness line(s) exist but $(( $(printf '%s\n' "$WIT" | grep -c . ) )) parse, so the fields the stream carried are not all in the capture"
	exit 1
fi

BADW=""
BADP=""
BADM=""
BADT=""
while IFS=' ' read -r wh wname wop1 wop2 wsurf wstrip wscx wscw wtexel wuvu wuvv wpred; do
	[ -z "${wh:-}" ] && continue
	if [ "$wop1" != "$WOP1" ] || [ "$wop2" != "$WOP2" ]; then
		BADW="$BADW $wh($wop1 $wop2, want $WOP1 $WOP2)"
	fi
	case "$wname" in
	*_fo1) ;;
	*) BADW="$BADW $wh(prog $wname, want fo1)" ;;
	esac
	if [ "$wsurf" = "0x00000000" ]; then
		BADP="$BADP $wh(surf 0)"
	fi
	case "$wstrip" in
	0) et="0,512"; ex="0"; ep="0x40404040" ;;
	1) et="300,1477"; ex="16"; ep="0x5a5a5a5a" ;;
	2) et="300,2042"; ex="32"; ep="0xa5a5a5a5" ;;
	3) et="600,512"; ex="48"; ep="0xc3c3c3c3" ;;
	*) et=""; ex=""; ep="" ;;
	esac
	if [ -z "$et" ]; then
		BADT="$BADT $wh(strip $wstrip)"
	else
		if [ "$wscx" != "$ex" ] || [ "$wscw" != "16" ]; then
			BADT="$BADT $wh(strip $wstrip scx $wscx scw $wscw, want $ex/16)"
		fi
		if [ "$wtexel" != "$et" ]; then
			BADT="$BADT $wh(strip $wstrip texel $wtexel, want $et)"
		fi
		if [ "$wpred" != "$ep" ]; then
			BADM="$BADM $wh(strip $wstrip pred $wpred, want $ep)"
		fi
	fi
done <<EOF
$WIT
EOF
if [ -n "$BADW" ]; then
	echo "VERDICT: invalid_sampler_not_carried -- the witness line reports a program or instruction words that are not the sampler the image's table names:$BADW . The words in the page are not kIr3SamTex, so this boot's box is not a fetch"
	exit 1
fi
if [ -n "$BADP" ]; then
	echo "VERDICT: invalid_subject_mismatch -- the witness line does not name a surface:$BADP . The descriptor's subject is not the one this boot exists to measure"
	exit 1
fi
if [ -n "$BADT" ]; then
	echo "VERDICT: invalid_strip_table -- the witness line's strip, scissor origin or texel is not the table this build writes:$BADT . The draw that ran is not the strip it claims to be, so its box cannot be attributed to a column range or a texel"
	exit 1
fi
if [ -n "$BADM" ]; then
	echo "VERDICT: invalid_marker_missing -- the witness line's prediction is not the marker dword its strip samples:$BADM . The surface does not carry the marker this boot relies on, so a matching box would not be the experiment's"
	exit 1
fi

# ------------------------------------- 5. the box, the join and the bbox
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
	echo "VERDICT: invalid_no_bbox -- $NHISTRAW histogram line(s) exist and parse, but no 'bbox seq' message carries a parsable bounding box, so this image predates the bbox measurement and cannot say where any value is"
	exit 1
fi

box_values() {   # $1 = hist record -> "dword:count"
	printf '%s\n' "$1" | cut -d'|' -f4 | tr ' ' '\n' | awk -F: 'NF == 2 && $1 != "" && $2 + 0 > 0'
}
bbox_of() {      # SEQ -> one line per populated slot: "0xdw count r0 r1 c0 c1"
	printf '%s\n' "$BBOX" | awk -F'|' -v s="$1" '$1 == s { print $2; exit }' |
	    tr ' ' '\n' |
	    sed -n 's|^0x\([0-9a-f]*\)/\([0-9]*\)/r\([0-9]*\)-\([0-9]*\)/c\([0-9]*\)-\([0-9]*\)$|0x\1 \2 \3 \4 \5 \6|p' |
	    awk '$2 + 0 > 0'
}
hist_lookup() {  # $1 = seq, $2 = tgt
	printf '%s\n' "$HIST" | awk -F'|' -v s="$1" -v t="$2" '$1 == s && $7 == t && $6 == 64 { print; exit }'
}

BANDS=$(printf '%s\n' "$BAND" | sed -n 's/.*phys \(0x[0-9a-f]*\) landed \([0-9]*\) changed \([0-9]*\)\/[0-9]* .*band \([0-9]*x[0-9]*\) seq \([0-9]*\)\.\.\([0-9]*\) prog ca_uber_fragment_lp0_cp0_\([a-z0-9]*\).*/\5 \6 \7 \2 \3 \1 \4/p')

# PAIR THE TWO STREAMS BY ORDER, ALIGNED AT THE END. Both lists are in draw
# order (the witness is printed before the draw, the b587 line after it). A
# capture is a ramoops tail, so the END is the complete side: if the tail cut
# into the middle of a pair, drop the leading lines of the longer list.
NW=$(printf '%s\n' "$WIT" | grep -c . )
NB=$(printf '%s\n' "$BANDS" | grep -c . )
if [ "$NW" -lt "$NB" ]; then
	BANDS=$(printf '%s\n' "$BANDS" | tail -n "$NW")
elif [ "$NB" -lt "$NW" ]; then
	WIT=$(printf '%s\n' "$WIT" | tail -n "$NB")
fi
PAIRS=$(paste <(printf '%s\n' "$WIT") <(printf '%s\n' "$BANDS"))

# ------------------------------------- 6. classify every paired band draw
NSCAN=0
NMISS=0
NSHORT=0
NMIX=0
NMATCH=0
NBAD=0
NUNCLIP=0
NSHIFT=0
DETAIL=""
PALIGNTXT=""
BADTXT=""
MIXTXT=""
SHORTTXT=""
SHIFTTXT=""
UNCLIPTXT=""
STRSET=""
UIGN=0
NPAlIGN=0
while read -r wh wname wop1 wop2 wsurf wstrip wscx wscw wtexel wuvu wuvv wpred s0 s1 prog landed changed phys bwsize; do
	[ -z "${wh:-}" ] && continue
	[ "$landed" = "4" ] || continue
	if [ "$wh" != "$bwsize" ]; then
		NPAlIGN=$((NPAlIGN + 1))
		PALIGNTXT="$PALIGNTXT $wh(witness) vs $bwsize(band seq $s0..$s1)"
		continue
	fi
	if [ "$wsurf" != "$phys" ]; then
		BADTXT="$BADTXT $wh(witness surf $wsurf, draw target $phys)"
		continue
	fi
	NSCAN=$((NSCAN + 1))
	STRSET="$STRSET $wstrip"
	want=$((s1 - 1))
	rec=$(hist_lookup "$want" "$phys")
	if [ -z "$rec" ]; then
		NMISS=$((NMISS + 1))
		continue
	fi
	seen=$(printf '%s\n' "$rec" | cut -d'|' -f3)
	if [ "$seen" = "4096" ]; then
		# the draw painted the whole box: the scissor did not clip it
		NUNCLIP=$((NUNCLIP + 1))
		UNCLIPTXT="$UNCLIPTXT $wh(strip $wstrip, $seen of 4096 changed)"
		continue
	fi
	if [ "$seen" != "1024" ]; then
		NSHORT=$((NSHORT + 1))
		SHORTTXT="$SHORTTXT $wh(strip $wstrip, $seen of 4096 changed, want 1024)"
		continue
	fi
	n=$(bbox_of "$want" | grep -c .)
	if [ "$n" -gt 1 ]; then
		NMIX=$((NMIX + 1))
		MIXTXT="$MIXTXT $wh($n distinct: $(printf '%s' "$rec" | cut -d'|' -f4))"
		continue
	fi
	dw=$(box_values "$rec" | head -1 | cut -d: -f1)
	if [ -z "$dw" ]; then
		NMISS=$((NMISS + 1))
		continue
	fi
	# the one bbox line: "0xdw count r0 r1 c0 c1"
	set -- $(bbox_of "$want" | head -1)
	bc0="${5:-x}"; bc1="${6:-x}"; br0="${3:-x}"; br1="${4:-x}"; bcnt="${2:-x}"
	wantc0=$((wstrip * 16))
	wantc1=$((wantc0 + 15))
	if [ "$bc0" != "$wantc0" ] || [ "$bc1" != "$wantc1" ] ||
	   [ "$br0" != "0" ] || [ "$br1" != "63" ]; then
		NSHIFT=$((NSHIFT + 1))
		SHIFTTXT="$SHIFTTXT $wh(strip $wstrip value $dw bbox r$br0-$br1/c$bc0-$bc1, want r0-63/c$wantc0-$wantc1)"
		continue
	fi
	if [ "$dw" = "$wpred" ]; then
		NMATCH=$((NMATCH + 1))
		DETAIL="$DETAIL s$wstrip($wtexel=$dw c$wantc0-$wantc1)"
	else
		NBAD=$((NBAD + 1))
		note=""
		case "$dw" in
		0xff80*) note=" -- that is a page C texel, not the surface" ;;
		0x40404040) [ "$wstrip" = "3" ] && note=" -- that is strip 0's row-512 dword: u did not select the column" ;;
		esac
		BADTXT="$BADTXT $wh(strip $wstrip texel $wtexel: predicted $wpred, measured $dw$note)"
		if [ "$wstrip" = "3" ] && [ "$dw" = "0x40404040" ]; then
			UIGN=$((UIGN + 1))
		fi
	fi
done <<EOF
$PAIRS
EOF

if [ "$NPAlIGN" -gt 0 ]; then
	echo "VERDICT: invalid_pairing -- $NPAlIGN of the paired (witness, band) lines disagree on the band size:$PALIGNTXT . The witness is printed before the draw and the b587 line after it, so the two lists pair one-to-one in order; a disagreement means a line was lost or corrupted and the witness can no longer be attributed to the box it is being compared with. The capture is readable line by line, but this pairing is not a measurement"
	exit 1
fi
if [ -n "${BADTXT:-}" ] &&
   printf '%s\n' "$BADTXT" | grep -q 'witness surf'; then
	echo "VERDICT: invalid_subject_mismatch -- a witness names a surface that is not the draw's target:$BADTXT . The descriptor's subject and the target moved apart, so the box cannot be attributed to the surface the CPU read"
	exit 1
fi

if [ "$NSCAN" -eq 0 ]; then
	echo "VERDICT: partial_no_band -- $NWIT band draw(s) parsed but none paired with a landed band line, so no draw's box can be compared with a prediction"
	exit 1
fi
if [ "$NMISS" -gt 0 ]; then
	echo "VERDICT: partial_no_histogram -- $NMISS of $NSCAN strip band draw(s) have no surface histogram at their own seq and target, so the prediction was never compared with a measurement"
	exit 1
fi
if [ "$NSHORT" -gt 0 ]; then
	echo "VERDICT: partial_strip_box -- $NSHORT of $NSCAN strip box(es) did not change exactly the strip's 1024 dwords:$SHORTTXT . A strip of 16 columns over 64 rows is 1024 fragments; anything else is a different scissor than the one this boot wrote"
	exit 1
fi
if [ "$NMIX" -gt 0 ]; then
	echo "VERDICT: partial_strip_mixed -- $NMIX of $NSCAN strip box(es) carry more than one distinct dword:$MIXTXT . A constant UV samples one texel, so a mixed box is a different observation and not an answer to this question"
	exit 1
fi
if [ "$NUNCLIP" -gt 0 ]; then
	echo "VERDICT: strip_unclipped -- $NUNCLIP of $NSCAN strip draw(s) painted the whole 64x64 box (4096 of 4096 changed):$UNCLIPTXT . The screen scissor did not clip the band, so the texel landed over the whole box and the placement this boot asks about did not happen"
	exit 0
fi
if [ "$NSHIFT" -gt 0 ]; then
	echo "VERDICT: strip_bbox_shifted -- $NSHIFT of $NSCAN strip draw(s) changed 1024 dwords but not in the strip's own columns:$SHIFTTXT . The scissor clipped something, but not where its origin and width said"
	exit 1
fi
if [ "$NBAD" -gt 0 ]; then
	if [ "$UIGN" -gt 0 ] && [ "$NBAD" -eq "$UIGN" ] && [ "$NMATCH" -gt 0 ]; then
		echo "VERDICT: strip_u_ignored -- strips 0..2 returned their own texels, but strip 3 (same row as strip 0, column 600) returned 0x40404040, strip 0's dword:$BADTXT . The u coordinate does not select the column on this surface; only v selects the row"
		exit 0
	fi
	echo "VERDICT: strip_wrong -- $NBAD of $NSCAN strip draw(s) are single dwords of the wrong value:$BADTXT . The draw landed in its strip and the fetch ran, but the value is not the texel its UV names"
	exit 0
fi
for k in 0 1 2 3; do
	if ! printf '%s\n' $STRSET | grep -qx "$k"; then
		echo "VERDICT: partial_strip_incomplete -- strip $k was never drawn in this capture (strips seen: $(printf '%s\n' $STRSET | sort -u | tr '\n' ' ')), so the four-strip ramp is not complete"
		exit 1
	fi
done
echo "VERDICT: strip_ramp -- all $NSCAN strip draws are single dwords in exactly 1024 changed fragments, each equal to its own strip's predicted texel and each confined to its own 16-column range:$DETAIL . Four scissored constant-UV draws placed four different texels in four adjacent column ranges: a piecewise-constant ramp with no varying"
exit 0
