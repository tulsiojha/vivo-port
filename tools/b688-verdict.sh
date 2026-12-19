#!/bin/bash
# b688 verdict -- DO DISTINCT PROBE TEXELS DISCRIMINATE THE UV?
#
#   tools/b688-verdict.sh [TAG]        (default b688, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS.
#
# WHY THIS IS A SEPARATE SCRIPT AND NOT A FLAG ON b687's. b687 proved the
# client's surface below row 512 is a uniform field (all 0x40404040), so no
# scan of it can name two different texels and the UV stays undiscriminated.
# b688 makes the subject non-uniform: the driver WRITES a distinct marker
# dword at one texel inside probe 2's third (0x5a5a5a5a) and one inside probe
# 3's third (0xa5a5a5a5), flushes the line to the point of coherency, and
# lets the b687 scan find them. Probe 1 keeps the surface's own 0x40404040.
#
#   every box == its own probe's -> uv_honoured. The UV selects the texel:
#   pred, >=2 distinct preds       the three UVs returned three different
#                                  dwords, one of them a marker only the
#                                  driver wrote.
#   every box == ONE dword,     -> uv_ignored. The sampler returned the same
#   though the preds differ       dword for different UVs: the UV is not
#                                  selecting the texel.
#   no probe found a distinct   -> uv_not_discriminated. REFUSE: the markers
#   texel (distinct 0 everywhere)  were not seen, so the UV is untested.
#   no witness names a marker   -> invalid_marker_missing. REFUSE: this boot
#   dword (0x5a5a5a5a/a5a5a5a5)   did not write its subject (wrong image or
#                                  the write failed), so a distinct reading
#                                  would not be the experiment's.
#   no draw had a non-zero      -> surf_degenerate. REFUSE to read zeros.
#   a scanned box has more than -> partial_surf_mixed. REFUSE.
#   a scanned box did not fill  -> partial_surf_box. REFUSE.
#
# THE WITNESS IS THE PRECONDITION. A b688 image whose stream did not carry
# fo1 (kIr3SamTex) would produce a box of some other program's output, so the
# per-draw witness line must be present AND carry the two instruction dwords
# `tools/ir3.py samtex b688` prints, the program name fo1, a surface address
# equal to the draw's target, and a probe index in 1..3. The identity string
# is folded into that same line (b684's lesson: a once-per-boot identity line
# falls out of the ramoops ring).

set -u

TAG="${1:-b688}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b688"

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
if [ -z "$BUILD" ] && grep -aq 'b688 UVDMARK band ' "$L"; then
	BUILD="$WANT"
fi
if [ -z "$BUILD" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture carries no build identity line that tools/ir3.py knows and no b688 per-draw witness line, so no program table applies to it and its draws cannot be named"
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
FULL=$(printf '%s\n' "$BAND" | grep -ac 'landed 4 changed 4096/4096')
FULL=${FULL:-0}
if [ "$FULL" -eq 0 ]; then
	echo "VERDICT: gpu_geometry_regressed -- $NBAND band draws reported but none retired with a full 4096/4096 box; geometry is the closed stage and a boot that lost it cannot be read"
	exit 1
fi

# ------------------------------------- 4. the sampler witness, the precondition
#
#   OP2 GPU8916 F4b-2b: b688 UVDMARK band WxH prog <name> op 0x........
#       0x........ surf 0x........ probe N texel TX,TY uv 0x........
#       0x........ pred 0x........ scan S
#
# One per band draw, in draw order, printed before the draw and before its
# b587 M3 line.
WRAW=$(grep -a 'b688 UVDMARK band ' "$L")
NWIT=$(printf '%s\n' "$WRAW" | grep -c . )
NWIT=${NWIT:-0}
if [ "$NWIT" -eq 0 ]; then
	echo "VERDICT: invalid_no_sampler_witness -- the capture carries the b688 identity but no 'b688 UVDMARK band ...' witness line, so nothing says the band's stream ran fo1 (kIr3SamTex) against the client's surface; a box from this boot would be some other program's output under a b688 name"
	exit 1
fi
#  band fields: WxH name op1 op2 surf probe texel uvU uvV pred scan distinct
WIT=$(printf '%s\n' "$WRAW" | sed -n 's/.*\(b688 UVDMARK band .* scan [0-9]* distinct [0-9]*\).*/\1/p' |
    awk '{print $4, $6, $8, $9, $11, $13, $15, $17, $18, $20, $22, $24}')
if [ -z "$WIT" ] || [ "$(printf '%s\n' "$WIT" | grep -c . )" -ne "$NWIT" ]; then
	echo "VERDICT: invalid_no_sampler_witness -- $NWIT witness line(s) exist but $(( $(printf '%s\n' "$WIT" | grep -c . ) )) parse, so the fields the stream carried are not all in the capture"
	exit 1
fi

BADW=""
BADP=""
BADM=""
while IFS=' ' read -r wh wname wop1 wop2 wsurf wprobe wtexel wuvu wuvv wpred wscan wdistinct; do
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
	case "$wprobe" in
	1|2|3) ;;
	*) BADP="$BADP $wh(probe $wprobe)" ;;
	esac
	case "${wdistinct:-}" in
	0) ;;
	1)
		case "$wprobe:$wpred" in
		2:0x5a5a5a5a|3:0xa5a5a5a5) ;;
		*) BADM="$BADM $wh(probe $wprobe distinct 1 pred $wpred, want probe 2 -> 0x5a5a5a5a, probe 3 -> 0xa5a5a5a5)" ;;
		esac ;;
	*) BADP="$BADP $wh(distinct ${wdistinct:-none})" ;;
	esac
done <<EOF
$WIT
EOF
if [ -n "$BADM" ]; then
	echo "VERDICT: invalid_marker_missing -- the witness line reports a probe whose texel differs from probe 1's but whose prediction is not one of the two marker dwords the driver writes:$BADM . The distinct reading is not the marker this boot placed, so the surface was not made non-uniform by the b688 code path and a distinct value would not be the experiment's"
	exit 1
fi
if [ -n "$BADW" ]; then
	echo "VERDICT: invalid_sampler_not_carried -- the witness line reports a program or instruction words that are not the sampler the image's table names:$BADW . The words in the page are not kIr3SamTex, so this boot's box is not a fetch"
	exit 1
fi
if [ -n "$BADP" ]; then
	echo "VERDICT: invalid_subject_mismatch -- the witness line does not name a surface and a probe index in 1..3:$BADP . The descriptor's subject or the UV is not the one this boot exists to measure"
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
NDEG=0
NMISS=0
NSHORT=0
NMIX=0
NMATCH=0
NBAD=0
NDIST=0
DETAIL=""
PALIGNTXT=""
BADTXT=""
MIXTXT=""
SHORTTXT=""
BOXALL=""
NPAlIGN=0
while read -r wh wname wop1 wop2 wsurf wprobe wtexel wuvu wuvv wpred wscan wdistinct s0 s1 prog landed changed phys bwsize; do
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
	if [ "$wscan" != "1" ] || [ "$wpred" = "0x00000000" ]; then
		NDEG=$((NDEG + 1))
		continue
	fi
	NSCAN=$((NSCAN + 1))
	[ "$wdistinct" = "1" ] && NDIST=$((NDIST + 1))
	want=$((s1 - 1))
	rec=$(hist_lookup "$want" "$phys")
	if [ -z "$rec" ]; then
		NMISS=$((NMISS + 1))
		continue
	fi
	seen=$(printf '%s\n' "$rec" | cut -d'|' -f3)
	if [ "$seen" != "4096" ]; then
		NSHORT=$((NSHORT + 1))
		SHORTTXT="$SHORTTXT $wh($seen of 4096 changed)"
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
	BOXALL="$BOXALL $dw"
	if [ "$dw" = "$wpred" ]; then
		NMATCH=$((NMATCH + 1))
		DETAIL="$DETAIL $wh(p$wprobe texel $wtexel=$wpred)"
	else
		NBAD=$((NBAD + 1))
		note=""
		case "$dw" in
		0xff80*) note=" -- that is a page C texel, not the surface" ;;
		esac
		BADTXT="$BADTXT $wh(p$wprobe texel $wtexel: predicted $wpred, measured $dw$note)"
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
	echo "VERDICT: surf_degenerate -- $NWIT band draw(s), $NDEG of them with no non-zero texel found below row 512 (scan 0 or a zero prediction), so no draw names a texel whose value is distinguishable from 'the fetch never happened'. A zero prediction is not a measurement"
	exit 1
fi
if [ "$NMISS" -gt 0 ]; then
	echo "VERDICT: partial_no_histogram -- $NMISS of $NSCAN scanned band draw(s) have no surface histogram at their own seq and target, so the prediction was never compared with a measurement"
	exit 1
fi
if [ "$NSHORT" -gt 0 ]; then
	echo "VERDICT: partial_surf_box -- $NSHORT of $NSCAN scanned band box(es) did not change all 4096 dwords:$SHORTTXT . A partial box is not a whole-box reading"
	exit 1
fi
if [ "$NMIX" -gt 0 ]; then
	echo "VERDICT: partial_surf_mixed -- $NMIX of $NSCAN scanned band box(es) carry more than one distinct dword:$MIXTXT . A constant UV samples one texel, so a mixed box is a different observation and not an answer to this question"
	exit 1
fi
if [ "$NDIST" -eq 0 ]; then
	echo "VERDICT: uv_not_discriminated -- $NSCAN scanned band draw(s), none of them from a probe whose texel dword differs from probe 1's (distinct 0 everywhere), so no marker texel was seen and the three predictions are the same dword: this capture cannot tell 'the UV selected that texel' from 'the sampler always reads one texel'. The markers were not placed or not found; the UV is untested"
	exit 1
fi
UNIQ=$(printf '%s\n' $BOXALL | sort -u | grep -c .)
if [ "$NSCAN" -ge 2 ] && [ "$UNIQ" -eq 1 ] && [ "$NMATCH" -lt "$NSCAN" ]; then
	echo "VERDICT: uv_ignored -- $NDIST probe(s) named texels with different CPU-read dwords, yet all $NSCAN scanned band box(es) carry the SAME dword $(printf '%s\n' $BOXALL | sort -u):$BADTXT . The sampler returned one texel for different UVs, so the UV is not selecting the texel"
	exit 0
fi
if [ "$NBAD" -gt 0 ] && [ "$NMATCH" -gt 0 ]; then
	echo "VERDICT: partial_uv_partial -- $NDIST distinct probe(s) were measured; $NMATCH of $NSCAN scanned boxes carry the predicted dword and $NBAD do not:$BADTXT . REFUSE to call it one answer: the same program on the same surface returns two different things"
	exit 1
fi
if [ "$NBAD" -gt 0 ]; then
	echo "VERDICT: uv_wrong -- $NDIST probe(s) named distinct texels; all $NBAD scanned band box(es) are single dwords and none equals its own probe's prediction:$BADTXT . The fetch ran and read something other than the pixel the descriptor and the UV name"
	exit 0
fi
echo "VERDICT: uv_honoured -- $NDIST of $NSCAN scanned band box(es) came from a probe whose texel differs from probe 1's, and every box equals its OWN probe's CPU-read dword:$DETAIL . Different UVs returned different surface texels: the UV selects the texel$([ "$NDEG" -gt 0 ] && echo " ($NDEG other band draw(s) had no non-zero probe and were not counted)")"
exit 0
