#!/bin/bash
# b690 verdict -- DOES THE FAILURE FOLLOW THE STRIP POSITION OR THE TEXEL?
#
#   tools/b690-verdict.sh [TAG]        (default b690, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS.
#
# WHY THIS IS A SEPARATE SCRIPT AND NOT A FLAG ON b689's. b689 (docs/11
# 7.250) placed its scissor strips exactly -- 1024 of 4096 changed, bbox
# r0-63 / c=16k..16k+15 -- and read back:
#
#   strip 0  (0,512)     -> 0x00000000  the surface's own dword that boot
#   strip 1  (300,1477)  -> 0x5a5a5a5a  its own texel
#   strip 2  (300,2042)  -> 0x5a5a5a5a  NOT 0xa5a5a5a5 (strip 1's texel)
#   strip 3  (600,512)   -> 0x5a5a5a5a  NOT 0xc3c3c3c3 (strip 1's texel)
#
# b689 could not say WHY: its strip order equalled its texel order, so
#   H1 (positional) -- the 3rd and 4th draw of a pass reuse the 2nd draw's
#                      UV (a fresh-coordinate failure, docs/11 7.106/7.118)
#   H2 (texel)      -- the fetch of the texels (300,2042) and (600,512) is
#                      the one that goes wrong (a stale/aliased fetch, b436)
# predict the same picture.
#
# b690 DECOUPLES THEM: same four strips, same four texels, same scissor,
# same fo1; the strip->texel table is PERMUTED so the two texels that
# failed in b689 sit in strips 0 and 1, and the two that succeeded sit in
# strips 2 and 3:
#
#   strip 0  cols  0..15  texel (300,2042) 0xa5a5a5a5  b688 marker 2
#   strip 1  cols 16..31  texel (600,512)  0xc3c3c3c3  b690 marker 3
#   strip 2  cols 32..47  texel (0,512)    0xd8d8d8d8  b690 marker 0
#   strip 3  cols 48..63  texel (300,1477) 0x5a5a5a5a  b688 marker 1
#
# AND every prediction is now a DRIVER-WRITTEN marker: b690 writes MARK0
# 0xd8d8d8d8 at (0,512), the first texel of probe 1's scan, so no strip
# predicts the client's own frame (b689's stale-prediction lesson: a fixed
# prediction taken from a previous boot is stale when the subject is the
# client's frame).
#
# OUTCOMES (all require 1024 changed, one distinct dword, bbox in the
# strip's own columns -- the b689 placement gate):
#   all four strips == their pred                        -> strip_ramp
#   strips 0,1 == their pred, strips 2,3 == strip 1's
#     pred (0xc3c3c3c3) in every draw                    -> strip_permute_positional
#   strips 2,3 == their pred, strips 0,1 wrong           -> strip_permute_texel
#   anything else                                        -> strip_wrong
#
# THE WITNESS IS THE PRECONDITION. The per-draw witness line must carry the
# two instruction dwords `tools/ir3.py samtex b690` prints, the program name
# fo1, a surface address equal to the draw's target, a strip index in 0..3,
# scx = 16*strip, scw = 16, and the strip's own texel and prediction. The
# identity string is folded into that same line (b684's lesson).

set -u

TAG="${1:-b690}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b690"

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
if [ -z "$BUILD" ] && grep -aq 'b690 PERMUTE band ' "$L"; then
	BUILD="$WANT"
fi
if [ -z "$BUILD" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture carries no build identity line that tools/ir3.py knows and no b690 per-draw witness line, so no program table applies to it and its draws cannot be named"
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
#   OP2 GPU8916 F4b-2b: b690 PERMUTE band WxH prog <name> op 0x........
#       0x........ surf 0x........ strip K scx X scw W texel TX,TY
#       uv 0x........ 0x........ pred 0x........
#
# One per band draw, in draw order, printed before the draw and before its
# b587 M3 line.
WRAW=$(grep -a 'b690 PERMUTE band ' "$L")
NWIT=$(printf '%s\n' "$WRAW" | grep -c . )
NWIT=${NWIT:-0}
if [ "$NWIT" -eq 0 ]; then
	echo "VERDICT: invalid_no_sampler_witness -- the capture carries the b690 identity but no 'b690 PERMUTE band ...' witness line, so nothing says the band's stream ran fo1 (kIr3SamTex) against the client's surface; a box from this boot would be some other program's output under a b690 name"
	exit 1
fi
#  band fields: WxH name op1 op2 surf strip scx scw texel uvU uvV pred
WIT=$(printf '%s\n' "$WRAW" | sed -n 's/.*\(b690 PERMUTE band .* pred 0x[0-9a-f]*\).*/\1/p' |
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
	# b690's PERMUTED table: strip -> (texel, scx, pred)
	case "$wstrip" in
	0) et="300,2042"; ex="0";  ep="0xa5a5a5a5" ;;
	1) et="600,512";  ex="16"; ep="0xc3c3c3c3" ;;
	2) et="0,512";    ex="32"; ep="0xd8d8d8d8" ;;
	3) et="300,1477"; ex="48"; ep="0x5a5a5a5a" ;;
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
	echo "VERDICT: invalid_strip_table -- the witness line's strip, scissor origin or texel is not the PERMUTED table this build writes:$BADT . The draw that ran is not the strip it claims to be, so its box cannot be attributed to a column range or a texel"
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

# PAIR THE TWO STREAMS BY ORDER, ALIGNED ON THE BAND SIZE. Both lists are in
# draw order (the witness is printed before the draw, the b587 line after it).
# The console is not atomic: a b587 line can be garbled by an interleaved
# record and drop out of the band list (b690's own capture lost its LAST one
# to a logd abort), so the two lists can differ in length -- and the lost line
# may sit at either end (a live capture is cut at the END; a ramoops tail at
# the START). So neither end is privileged: the alignment is chosen by the
# one field both records carry, the band size WxH. Exactly one alignment must
# agree. If neither does the capture really is mispaired, and if both do the
# pairing is ambiguous; both refuse as invalid_pairing.
NW=$(printf '%s\n' "$WIT" | grep -c . )
NB=$(printf '%s\n' "$BANDS" | grep -c . )
AMBIG=0
if [ "$NW" -eq "$NB" ]; then
	PAIRS=$(paste <(printf '%s\n' "$WIT") <(printf '%s\n' "$BANDS"))
else
	WSZ=($(printf '%s\n' "$WIT" | awk '{print $1}'))
	BSZ=($(printf '%s\n' "$BANDS" | awk '{print $7}'))
	NS=$NW
	[ "$NB" -lt "$NS" ] && NS=$NB
	align_ok() {   # $1 = witness offset, $2 = band offset, $3 = count
		local i
		for ((i = 0; i < $3; i++)); do
			[ "${WSZ[$(( $1 + i ))]}" = "${BSZ[$(( $2 + i ))]}" ] || return 1
		done
		return 0
	}
	OKS=0; OKE=0
	align_ok 0 0 "$NS" && OKS=1
	align_ok $((NW - NS)) $((NB - NS)) "$NS" && OKE=1
	if [ "$OKS" = 1 ] && [ "$OKE" = 0 ]; then
		WO=0; BO=0
	elif [ "$OKE" = 1 ] && [ "$OKS" = 0 ]; then
		WO=$((NW - NS)); BO=$((NB - NS))
	else
		WO=0; BO=0
		[ "$OKS" = 1 ] && [ "$OKE" = 1 ] && AMBIG=1
	fi
	WIT=$(printf '%s\n' "$WIT" | tail -n +$((WO + 1)) | head -n "$NS")
	BANDS=$(printf '%s\n' "$BANDS" | tail -n +$((BO + 1)) | head -n "$NS")
	PAIRS=$(paste <(printf '%s\n' "$WIT") <(printf '%s\n' "$BANDS"))
fi
if [ "$AMBIG" = 1 ]; then
	echo "VERDICT: invalid_pairing -- the witness list ($NW) and the band list ($NB) differ in length and the band size cannot choose the alignment: dropping the leading OR the trailing witnesses both leave every size matching, so which witness lost its band line is not determined and no pair can be attributed to a draw"
	exit 1
fi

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
NPAlIGN=0
# per-strip tallies: matched / failed
M0=0; M1=0; M2=0; M3=0
B0=0; B1=0; B2=0; B3=0
OBS=""      # "sK=dw" for every scanned draw, in draw order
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
	OBS="$OBS s$wstrip=$dw"
	if [ "$dw" = "$wpred" ]; then
		NMATCH=$((NMATCH + 1))
		case "$wstrip" in
		0) M0=$((M0 + 1)) ;;
		1) M1=$((M1 + 1)) ;;
		2) M2=$((M2 + 1)) ;;
		3) M3=$((M3 + 1)) ;;
		esac
		DETAIL="$DETAIL s$wstrip($wtexel=$dw c$wantc0-$wantc1)"
	else
		NBAD=$((NBAD + 1))
		case "$wstrip" in
		0) B0=$((B0 + 1)) ;;
		1) B1=$((B1 + 1)) ;;
		2) B2=$((B2 + 1)) ;;
		3) B3=$((B3 + 1)) ;;
		esac
		note=""
		case "$dw" in
		0xff80*) note=" -- that is a page C texel, not the surface" ;;
		0xc3c3c3c3) note=" -- that is strip 1's texel (600,512)" ;;
		0xd8d8d8d8) note=" -- that is strip 2's texel (0,512)" ;;
		0xa5a5a5a5) note=" -- that is strip 0's texel (300,2042)" ;;
		0x5a5a5a5a) note=" -- that is strip 3's texel (300,1477)" ;;
		esac
		BADTXT="$BADTXT $wh(strip $wstrip texel $wtexel: predicted $wpred, measured $dw$note)"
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
	# H1 (positional): strips 0 and 1 read their own permuted texels and
	# strips 2 and 3 repeat strip 1's texel (0xc3c3c3c3) -- the b689
	# failure shape, now with the failing texels in strips 0 and 1.
	if [ "$M0" -gt 0 ] && [ "$M1" -gt 0 ] && [ "$B2" -gt 0 ] && [ "$M2" -eq 0 ] && [ "$M3" -eq 0 ] &&
	   [ -z "$(printf '%s\n' "$OBS" | tr ' ' '\n' | grep -E '^s[23]=' | grep -v '^s[23]=0xc3c3c3c3$')" ]; then
		echo "VERDICT: strip_permute_positional -- strips 0 and 1 read their own permuted texels (0xa5a5a5a5, 0xc3c3c3c3) but strips 2 and 3 both returned 0xc3c3c3c3, strip 1's texel, in every draw:$BADTXT . The failure follows the DRAW POSITION (the 3rd and 4th draw of a pass reuse the 2nd draw's UV), not the texel -- the texels that failed in b689 ((300,2042) and (600,512)) are in strips 0 and 1 here and they succeeded"
		exit 0
	fi
	# H2 (texel): strips 2 and 3 read their own texels (the two that
	# succeeded in b689) and strips 0 and 1 are the ones that fail.
	if [ "$M2" -gt 0 ] && [ "$M3" -gt 0 ] && [ "$B0" -gt 0 ] && [ "$M0" -eq 0 ] && [ "$M1" -eq 0 ]; then
		echo "VERDICT: strip_permute_texel -- strips 2 and 3 read their own texels (0xd8d8d8d8, 0x5a5a5a5a) but strips 0 and 1 failed:$BADTXT . The failure follows the TEXEL (the two texels that failed in b689, (300,2042) and (600,512), failed again in strips 0 and 1), not the draw position"
		exit 0
	fi
	echo "VERDICT: strip_wrong -- $NBAD of $NSCAN strip draw(s) are single dwords of the wrong value:$BADTXT . The draw landed in its strip and the fetch ran, but the pattern matches neither the positional nor the texel hypothesis (observed:$OBS)"
	exit 0
fi
for k in 0 1 2 3; do
	if ! printf '%s\n' $STRSET | grep -qx "$k"; then
		echo "VERDICT: partial_strip_incomplete -- strip $k was never drawn in this capture (strips seen: $(printf '%s\n' $STRSET | sort -u | tr '\n' ' ')), so the four-strip ramp is not complete"
		exit 1
	fi
done
echo "VERDICT: strip_ramp -- all $NSCAN strip draws are single dwords in exactly 1024 changed fragments, each equal to its own strip's predicted texel and each confined to its own 16-column range:$DETAIL . The PERMUTED table read back in full: the texel follows the UV, not the strip position -- four scissored constant-UV draws placed four different driver-written markers in four adjacent column ranges"
exit 0
