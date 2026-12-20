#!/bin/bash
# b694 verdict -- THE STRIP SAMPLER WITH THE ROTATED CONSTANT BLOCK.
#
#   tools/b694-verdict.sh [TAG]        (default b694, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS.
#
# WHAT b694 ASKS. b689/b690's strip sampler (fo1, kIr3SamTex, the client's
# surface as mip[0], the permuted UV table, a 16-column scissor per strip)
# returned strip 1's texel (0xc3c3c3c3) for strips 2 and 3, and b691-b693
# showed why: the constant block sat at the shared address 0 and the FS read
# a stale block (the block the second draw of the pass wrote) for draws 3
# and 4. b693 measured that the stale was keyed by ADDRESS: with the block
# at 512 + 128*strip every echo draw read its own block. b694 runs the same
# sampler stream with that slot rotation.
#
# THE WITNESS (the precondition). One `b694 ROTATE band ...` line per band
# draw, printed before the draw:
#
#   b694 ROTATE band WxH prog <name> op 0x.. 0x.. surf 0x.. strip K off O
#        scx X scw W texel TX,TY uv 0x.. 0x.. pred 0x..
#
# The verdict checks: the program words are kIr3SamTex and the name fo1, the
# surface is non-zero, the strip is 0..3, off == 512 + 128*strip (the slot
# the stream's const load names), scx == 16*strip, scw == 16, the texel and
# the UV words are the strip's row of the PERMUTED table, and pred is the
# driver-written marker of that texel.
#
# OUTCOMES (all require 1024 changed, one distinct dword, bbox in the strip's
# own columns -- the b689 placement gate):
#   all four strips == their pred                        -> strip_ramp
#   strips 0,1 == their pred, strips 2,3 == strip 1's
#     pred (0xc3c3c3c3) in every draw                    -> strip_permute_positional
#   strips 2,3 == their pred, strips 0,1 wrong           -> strip_permute_texel
#   anything else                                        -> strip_wrong
#
set -u

TAG="${1:-b694}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b694"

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
if [ -z "$BUILD" ] && grep -aq 'b694 ROTATE band ' "$L"; then
	BUILD="$WANT"
fi
if [ -z "$BUILD" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture carries no build identity line that tools/ir3.py knows and no b694 per-draw witness line, so no program table applies to it and its draws cannot be named"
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
#   OP2 GPU8916 F4b-2b: b694 ROTATE band WxH prog <name> op 0x........
#       0x........ surf 0x........ strip K off O scx X scw W texel TX,TY
#       uv 0x........ 0x........ pred 0x........
#
# One per band draw, in draw order, printed before the draw and before its
# b587 M3 line.
WRAW=$(grep -a 'b694 ROTATE band ' "$L")
NWIT=$(printf '%s\n' "$WRAW" | grep -c . )
NWIT=${NWIT:-0}
if [ "$NWIT" -eq 0 ]; then
	echo "VERDICT: invalid_no_sampler_witness -- the capture carries the b694 identity but no 'b694 ROTATE band ...' witness line, so nothing says the band's stream ran fo1 (kIr3SamTex) against the client's surface; a box from this boot would be some other program's output under a b694 name"
	exit 1
fi
#  band fields: WxH name op1 op2 surf strip off scx scw texel uvU uvV pred
WIT=$(printf '%s\n' "$WRAW" | sed -n 's/.*\(b694 ROTATE band .* pred 0x[0-9a-f]*\).*/\1/p' |
    awk '{print $4, $6, $8, $9, $11, $13, $15, $17, $19, $21, $23, $24, $26}')
if [ -z "$WIT" ] || [ "$(printf '%s\n' "$WIT" | grep -c . )" -ne "$NWIT" ]; then
	echo "VERDICT: invalid_no_sampler_witness -- $NWIT witness line(s) exist but $(( $(printf '%s\n' "$WIT" | grep -c . ) )) parse, so the fields the stream carried are not all in the capture"
	exit 1
fi

BADW=""
BADP=""
BADM=""
BADT=""
BADF=""
while IFS=' ' read -r wh wname wop1 wop2 wsurf wstrip woff wscx wscw wtexel wuvu wuvv wpred; do
	[ -z "${wh:-}" ] && continue
	want_off=$((512 + 128 * wstrip))
	if [ "$woff" != "$want_off" ]; then
		BADF="$BADF $wh(strip $wstrip off $woff, want $want_off)"
	fi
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
	# the PERMUTED table (b690, unchanged): strip -> (texel, scx, pred)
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
		case "$wstrip" in
		0) eu="0x3e77c157"; ev="0x3f6ccfc5" ;;
		1) eu="0x3ef78c93"; ev="0x3e6dae60" ;;
		2) eu="0x39d310e7"; ev="0x3e6dae60" ;;
		3) eu="0x3e77c157"; ev="0x3f2b4dea" ;;
		esac
		if [ "$wuvu" != "$eu" ] || [ "$wuvv" != "$ev" ]; then
			BADT="$BADT $wh(strip $wstrip uv $wuvu $wuvv, want $eu $ev)"
		fi
		if [ "$wpred" != "$ep" ]; then
			BADM="$BADM $wh(strip $wstrip pred $wpred, want $ep)"
		fi
	fi
done <<EOF
$WIT
EOF
if [ -n "$BADF" ]; then
	echo "VERDICT: invalid_block_offset -- the witness names a constant-block offset that is not the strip's own slot 512 + 128*strip:$BADF . The stream this boot measured did not carry the rotated block address, so the question b694 asks (does the sampler read its own block) was not put to the GPU"
	exit 1
fi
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

# ------------------------------------- 5b. one boot, one surface
#
# A CAPTURE CAN HOLD TWO BOOTS. A ramoops ring is the PREVIOUS boot's
# console (it ends at `dump_end ... COMPLETE`) and the live console follows
# it. Each boot allocates the client's surface afresh, so the draw target
# (the witness's `surf`, the surface's physical address) is the boot
# boundary: the same boot's band draws all name one target. A boot's run is
# the set of paired draws that name one target. Only a run that drew ALL
# FOUR strips is a measurement of the ramp -- b694's own capture holds boot
# 1's ring (8 draws, strips 0..3 twice) plus boot 2's live run, which stopped
# after two draws (its client quad took the surface back) and whose strip 0
# sampled a texel boot 2 had not marked. Counting that second boot's draws
# as part of the first boot's ramp turned a complete ramp into `strip_wrong`
# -- the two runs are different boots and cannot complete each other.
#
# The pairing is checked FIRST: a pair whose witness and band line disagree
# on the size or the target is a mispairing, and grouping a mispaired list
# would attribute strips to the wrong boot.
PRE_BAD=""
PRE_SURF=""
while read -r wh wname wop1 wop2 wsurf wstrip woff wscx wscw wtexel wuvu wuvv wpred s0 s1 prog landed changed phys bwsize; do
	[ -z "${wh:-}" ] && continue
	[ "$landed" = "4" ] || continue
	if [ "$wh" != "$bwsize" ]; then
		PRE_BAD="$PRE_BAD $wh(witness) vs $bwsize(band seq $s0..$s1)"
		continue
	fi
	if [ "$wsurf" != "$phys" ]; then
		PRE_SURF="$PRE_SURF $wh(witness surf $wsurf, draw target $phys)"
	fi
done <<EOF
$PAIRS
EOF
if [ -n "$PRE_BAD" ]; then
	echo "VERDICT: invalid_pairing -- the paired (witness, band) lines disagree on the band size:$PRE_BAD . The witness is printed before the draw and the b587 line after it, so the two lists pair one-to-one in order; a disagreement means a line was lost or corrupted and the witness can no longer be attributed to the box it is being compared with. The capture is readable line by line, but this pairing is not a measurement"
	exit 1
fi
if [ -n "$PRE_SURF" ]; then
	echo "VERDICT: invalid_subject_mismatch -- a witness names a surface that is not the draw's target:$PRE_SURF . The descriptor's subject and the target moved apart, so the box cannot be attributed to the surface the CPU read"
	exit 1
fi

GROUPINFO=$(printf '%s\n' "$PAIRS" | awk '
	$17 != "4" { next }
	{ t = $5; s = $6; n[t]++; seen[t " " s] = 1 }
	END {
		for (t in n) {
			ss = ""
			for (k in seen) {
				split(k, a, " ")
				if (a[1] == t) ss = ss " " a[2]
			}
			print t, n[t], ss
		}
	}' | sort)
NCOMPLETE=0
JUDGE_T=""
GROUPSTXT=""
while read -r gt gn gstrips; do
	[ -z "${gt:-}" ] && continue
	comp=1
	for k in 0 1 2 3; do
		printf '%s\n' $gstrips | grep -qx "$k" || comp=0
	done
	GROUPSTXT="$GROUPSTXT $gt($gn draw(s), strips $(printf '%s' "$gstrips" | tr ' ' ','))"
	if [ "$comp" = 1 ]; then
		NCOMPLETE=$((NCOMPLETE + 1))
		JUDGE_T="$gt"
	fi
done <<EOF
$GROUPINFO
EOF
if [ "$NCOMPLETE" -eq 0 ]; then
	echo "VERDICT: partial_strip_incomplete -- no single boot's run drew all four strips, so the four-strip ramp is not complete; the paired draws group by surface (one surface per boot):$GROUPSTXT . A strip drawn in another boot cannot complete this one's ramp"
	exit 1
fi
if [ "$NCOMPLETE" -gt 1 ]; then
	echo "VERDICT: invalid_boot_mix -- the capture holds $NCOMPLETE complete four-strip runs on different surfaces:$GROUPSTXT . Each boot allocates the surface afresh, so these are different boots' runs; this script judges one boot's run and cannot say which one a single verdict would be about"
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
EXCL=""
# per-strip tallies: matched / failed
M0=0; M1=0; M2=0; M3=0
B0=0; B1=0; B2=0; B3=0
OBS=""      # "sK=dw" for every scanned draw, in draw order
while read -r wh wname wop1 wop2 wsurf wstrip woff wscx wscw wtexel wuvu wuvv wpred s0 s1 prog landed changed phys bwsize; do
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
	if [ "$wsurf" != "$JUDGE_T" ]; then
		# another boot's (incomplete) run: not part of the judged ramp
		erec=$(hist_lookup "$((s1 - 1))" "$phys")
		edw=$(box_values "$erec" | head -1 | cut -d: -f1)
		EXCL="$EXCL s$wstrip@$wsurf=${edw:-none}"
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

EXCLTXT=""
if [ -n "${EXCL:-}" ]; then
	EXCLTXT=" Not judged: $(printf '%s\n' $EXCL | grep -c .) draw(s) from another boot's incomplete run (target != $JUDGE_T):$EXCL -- excluded because one boot's run is the draws on one surface and only a run with all four strips is a measurement"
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
	echo "VERDICT: strip_unclipped -- $NUNCLIP of $NSCAN strip draw(s) painted the whole 64x64 box (4096 of 4096 changed):$UNCLIPTXT . The screen scissor did not clip the band, so the texel landed over the whole box and the placement this boot asks about did not happen$EXCLTXT"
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
		echo "VERDICT: strip_permute_positional -- strips 0 and 1 read their own permuted texels (0xa5a5a5a5, 0xc3c3c3c3) but strips 2 and 3 both returned 0xc3c3c3c3, strip 1's texel, in every draw:$BADTXT . The failure follows the DRAW POSITION (the 3rd and 4th draw of a pass reuse the 2nd draw's UV), not the texel -- the texels that failed in b689 ((300,2042) and (600,512)) are in strips 0 and 1 here and they succeeded$EXCLTXT"
		exit 0
	fi
	# H2 (texel): strips 2 and 3 read their own texels (the two that
	# succeeded in b689) and strips 0 and 1 are the ones that fail.
	if [ "$M2" -gt 0 ] && [ "$M3" -gt 0 ] && [ "$B0" -gt 0 ] && [ "$M0" -eq 0 ] && [ "$M1" -eq 0 ]; then
		echo "VERDICT: strip_permute_texel -- strips 2 and 3 read their own texels (0xd8d8d8d8, 0x5a5a5a5a) but strips 0 and 1 failed:$BADTXT . The failure follows the TEXEL (the two texels that failed in b689, (300,2042) and (600,512), failed again in strips 0 and 1), not the draw position$EXCLTXT"
		exit 0
	fi
	echo "VERDICT: strip_wrong -- $NBAD of $NSCAN strip draw(s) are single dwords of the wrong value:$BADTXT . The draw landed in its strip and the fetch ran, but the pattern matches neither the positional nor the texel hypothesis (observed:$OBS)$EXCLTXT"
	exit 0
fi
for k in 0 1 2 3; do
	if ! printf '%s\n' $STRSET | grep -qx "$k"; then
		echo "VERDICT: partial_strip_incomplete -- strip $k was never drawn in this capture (strips seen: $(printf '%s\n' $STRSET | sort -u | tr '\n' ' ')), so the four-strip ramp is not complete"
		exit 1
	fi
done
echo "VERDICT: strip_ramp -- all $NSCAN strip draws are single dwords in exactly 1024 changed fragments, each equal to its own strip's predicted texel and each confined to its own 16-column range:$DETAIL . The PERMUTED table read back in full: the texel follows the UV, not the strip position -- four scissored constant-UV draws placed four different driver-written markers in four adjacent column ranges$EXCLTXT"
exit 0
