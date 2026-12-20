#!/bin/bash
# b696 verdict -- WHERE IS THE MINORITY, AND DOES THE RAIL FOLLOW THE SLOT OR
#                 THE CHANNEL?
#
#   tools/b696-verdict.sh [TAG]        (default b696, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS.
#
# b695 left `partial_fragcoord_unplaced`: every judged box was 3-valued (modal
# 0x?0404040 plus two rails at B, 112..162 fragments each) and a bounding box
# could not place them.  b696 answers both questions b695's refusal named:
#
#   1. THE PER-ROW HISTOGRAM (read-only instrument).  For every non-modal slot
#      of a gated box the driver prints `rows`, `cols` (64 two-hex-digit bins)
#      and `par` (ee/eo/oe/oo).  The shape class is computed from those:
#        both dimensions concentrated      -> lattice
#        rows only / columns only          -> rowband / colband
#        neither                           -> uniform (a scatter)
#      "concentrated" is nz*2 <= 64 AND max*64 >= 2*total, so a Poisson
#      scatter (which fills most rows) is not mistaken for a lattice.
#
#   2. THE READ-ORDER PROBE (the one variable).  fo14 replaces fo11 in the
#      cycle: slot 0 writes R <- r1.x, slot 1 G <- r3.x, slot 2 B <- r1.x.
#      Marker 0xc0.  In the band stream the majority is 0xc0404040; in the
#      arm-128 sweep band stream (registers 0/0/623, as measured in b695) it
#      is 0xc0800000.  The minority is classified relative to the majority:
#        R rails, B and G at the majority     -> order_slot
#        B rails, R and G at the majority     -> order_channel
#        both B and R rail                    -> order_both
#        no minority at all                   -> order_none
#
#      fo6 is the same-boot REFERENCE: it must reproduce b695's reading
#      (majority 0x40404040 / 0x40800000, minority with B at a rail and G/R
#      at the majority).  Anything else is `partial_reference_changed` -- the
#      boot moved more than the program.
#
# THE VERDICT TOKEN is `pass_order_<order>_shape_<shape>` (exit 0).  Every
# refusal exits 1 (or 2 for a missing encoder/log).
#
# PRECONDITIONS, as in b695: closure before identity; the b696 witness line
# (`b696 ORDER band WxH prog <name> hlsq1 0x.. XY 4->r1.x ZW 2->r0.z clip
# 0x.. hlsq3 0x.. fsfp N vsfp M`) must be present and carry ir3.py's values;
# the b674 BAND decode must name the registers ir3.py's table says; the
# row/col/parity sums must equal the slot's histogram count.

set -u

TAG="${1:-b696}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b696"

if ! READS=$(python3 "$IR3" reads 2>/dev/null); then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py could not be run, so the expected register encodings do not exist and nothing here can be checked"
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
	echo "VERDICT: gpu_no_capture -- $L is $SZ bytes: nothing was captured, so there is no boot to read and no image to identify"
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
if [ -z "$BUILD" ] && grep -aq 'b696 ORDER' "$L"; then
	BUILD="$WANT"
fi
if [ -z "$BUILD" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture carries no build identity line that tools/ir3.py knows and no b696 ORDER line, so no program table applies to it and its draws cannot be named"
	exit 1
fi
if [ "$BUILD" != "$WANT" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture identifies itself as $BUILD and this script judges $WANT only. $WANT's tokens describe $WANT's question, and a $BUILD capture does not contain that question's measurement"
	exit 1
fi

CYCLE=$(python3 "$IR3" cycle "$BUILD")
JUDGED="fo6 fo14"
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

# ------------------------------------- 6. the b696 witness, the precondition
WLINE=$(grep -a 'b696 ORDER band ' "$L" | head -1)
if [ -z "$WLINE" ]; then
	echo "VERDICT: invalid_no_order_witness -- the capture carries the b696 identity but no 'b696 ORDER band WxH prog <name> hlsq1 0x.. ... fsfp N vsfp M' witness line, so nothing says the band's stream carried the read-order probe; a reading from this boot would be about an unidentified stream"
	exit 1
fi
WV=$(printf '%s\n' "$WLINE" | sed -n 's/.*b696 ORDER band [0-9]*x[0-9]* prog \([a-z0-9_]*\) hlsq1 \(0x[0-9a-f]*\) XY 4->r1\.x ZW 2->r0\.z clip \(0x[0-9a-f]*\) hlsq3 \(0x[0-9a-f]*\) fsfp \([0-9]*\) vsfp \([0-9]*\).*/\1 \2 \3 \4 \5 \6/p')
if [ -z "$WV" ]; then
	echo "VERDICT: invalid_no_order_witness -- the b696 witness line is present but its prog/hlsq1/clip/hlsq3/fsfp/vsfp fields do not parse, so the values the stream carried are not in the capture"
	exit 1
fi
set -- $WV
WPROG="$1"
# The driver prints kOp2FsProgs[].name, the FULL name
# `ca_uber_fragment_lp0_cp0_fo14`; the cycle is short names (`fo14`). The
# prefix is stripped so the cycle check compares the same vocabulary.
WPROG="${WPROG#ca_uber_fragment_lp0_cp0_}"
if [ "$2 $3 $4" != "$WH1 $WCLIP $WH3" ]; then
	echo "VERDICT: invalid_order_not_carried -- the witness line reports hlsq1/clip/hlsq3 = $2 $3 $4 but the image's own constants are $WH1 $WCLIP $WH3, so the stream did not carry b696's coordinate stream"
	exit 1
fi
if [ "$5 $6" != "$WFSP $WVFP" ]; then
	echo "VERDICT: invalid_order_not_carried -- the witness line reports fsfp/vsfp = $5/$6 but this build's footprint is $WFSP/$WVFP, so the SP was not told the program's register count and this boot cannot say anything about the read order"
	exit 1
fi
case " $CYCLE " in
*" $WPROG "*) ;;
*)
	echo "VERDICT: invalid_order_not_carried -- the witness names prog $WPROG, which is not in b696's cycle ($CYCLE), so the line describes a draw this build did not select"
	exit 1 ;;
esac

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
HIST=$(grep -a ': surface histogram:' "$L" | sed -n 's/.*: [a-z]* histogram: \([0-9]*\) distinct in \([0-9]*\) changed -- \(.*\) other \([0-9]*\) seq \([0-9]*\) box \([0-9]*\) tgt \(0x[0-9a-f]*\) mark \([0-9]*\)$/\5|\1|\2|\3|\4|\6|\7|\8/p' | sed 's/ x/:/g')
BBOX=$(grep -a 'bbox seq ' "$L" | sed -n 's/.*: [a-z]* bbox seq \([0-9]*\) -- \(.*\)$/\1|\2/p')
# The slot is kept WITH its 0x prefix: box_values yields `0x%08x:count`, and
# row_of/col_of/par_of compare that key directly. (Capturing the hex digits
# without the prefix made every lookup miss -- found by b696-fixtures.py.)
ROWS=$(grep -a ': surface rows seq ' "$L" | sed -n 's/.*: surface rows seq \([0-9]*\) slot \(0x[0-9a-f]*\) -- \([0-9a-f]*\)$/\1|\2|\3/p')
COLS=$(grep -a ': surface cols seq ' "$L" | sed -n 's/.*: surface cols seq \([0-9]*\) slot \(0x[0-9a-f]*\) -- \([0-9a-f]*\)$/\1|\2|\3/p')
PARS=$(grep -a ': surface par seq ' "$L" | sed -n 's/.*: surface par seq \([0-9]*\) slot \(0x[0-9a-f]*\) -- ee \([0-9]*\) eo \([0-9]*\) oe \([0-9]*\) oo \([0-9]*\)$/\1|\2|\3|\4|\5|\6/p')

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

bbox_of() {      # SEQ -> "0xdw count r0 r1 c0 c1" per populated slot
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

# ------------------------------------------------- 11. the per-row histogram
#
# A judged box's minority slot must carry rows/cols/par lines, and their sums
# must equal the slot's count from the histogram line.  An instrument that
# prints a partial or disagreeing map is refused: the map IS the answer.
row_of() { printf '%s\n' "$ROWS" | awk -F'|' -v s="$1" -v d="$2" '$1 == s && $2 == d { print $3; exit }'; }
col_of() { printf '%s\n' "$COLS" | awk -F'|' -v s="$1" -v d="$2" '$1 == s && $2 == d { print $3; exit }'; }
par_of() { printf '%s\n' "$PARS" | awk -F'|' -v s="$1" -v d="$2" '$1 == s && $2 == d { print $3"|"$4"|"$5"|"$6; exit }'; }

sumhex() {   # a 128-hex-char string of 64 two-digit bins -> sum, nz, max
	printf '%s\n' "$1" | awk '
		function hv(h,   i, c, v) {
			v = 0
			for (i = 1; i <= length(h); i++) {
				c = substr(h, i, 1)
				v = v * 16 + index("0123456789abcdef", c) - 1
			}
			return v
		}
		{
			if (length($0) != 128) { print "BAD"; exit }
			s = 0; nz = 0; mx = 0;
			for (i = 1; i <= 64; i++) {
				v = hv(substr($0, 2*i-1, 2));
				s += v; if (v > 0) nz++; if (v > mx) mx = v;
			}
			print s, nz, mx
		}'
}

SHAPE_ROWS=""
SHAPE_CLASSES=""
SHAPE_DETAIL=""
NMIN=0
while IFS=' ' read -r tag prog seq phys; do
	[ "$tag" = "OK" ] || continue
	case " $JUDGED " in *" $prog "*) ;; *) continue ;; esac
	rec=$(hist_lookup "$seq" "$phys")
	[ -z "$rec" ] && continue
	box=$(printf '%s' "$rec" | cut -d'|' -f6)
	# modal slot
	modal=$(box_values "$rec" | sort -t: -k2 -nr | head -1 | cut -d: -f1)
	[ -z "$modal" ] && continue
	while IFS=: read -r dw cnt; do
		[ -z "$dw" ] && continue
		[ "$dw" = "$modal" ] && continue
		NMIN=$((NMIN + 1))
		rh=$(row_of "$seq" "$dw")
		ch=$(col_of "$seq" "$dw")
		ph=$(par_of "$seq" "$dw")
		if [ -z "$rh" ] || [ -z "$ch" ] || [ -z "$ph" ]; then
			echo "VERDICT: invalid_no_rowhist -- $prog seq $seq slot $dw carries a histogram count of $cnt but the per-row/col/parity lines are missing (rows='${rh:+yes}', cols='${ch:+yes}', par='${ph:+yes}'). The row map is the measurement this boot exists to take; a missing map is not a scatter"
			exit 1
		fi
		rs=$(sumhex "$rh"); cs=$(sumhex "$ch")
		if [ "$rs" = "BAD" ] || [ "$cs" = "BAD" ]; then
			echo "VERDICT: invalid_rowhist_mismatch -- $prog seq $seq slot $dw has a rows/cols string that is not 128 hex characters (truncated by the console or not printed whole), so the map cannot be summed"
			exit 1
		fi
		set -- $rs; rsum=$1; rnz=$2; rmax=$3
		set -- $cs; csum=$1; cnz=$2; cmax=$3
		ps=$(printf '%s' "$ph" | awk -F'|' '{ print $1 + $2 + $3 + $4 }')
		if [ "$rsum" -ne "$cnt" ] || [ "$csum" -ne "$cnt" ] || [ "$ps" -ne "$cnt" ]; then
			echo "VERDICT: invalid_rowhist_mismatch -- $prog seq $seq slot $dw: histogram count $cnt but rows sum $rsum, cols sum $csum, par sum $ps -- the map and the count disagree, so neither can be trusted"
			exit 1
		fi
		row_conc=0; col_conc=0
		if [ $((rnz * 2)) -le "$box" ] && [ $((rmax * box)) -ge $((2 * cnt)) ]; then row_conc=1; fi
		if [ $((cnz * 2)) -le "$box" ] && [ $((cmax * box)) -ge $((2 * cnt)) ]; then col_conc=1; fi
		if [ "$row_conc" -eq 1 ] && [ "$col_conc" -eq 1 ]; then cls="lattice"
		elif [ "$row_conc" -eq 1 ]; then cls="rowband"
		elif [ "$col_conc" -eq 1 ]; then cls="colband"
		else cls="uniform"; fi
		SHAPE_CLASSES="$SHAPE_CLASSES $cls"
		SHAPE_DETAIL="$SHAPE_DETAIL $prog/$dw x$cnt $cls(r nz$rnz max$rmax c nz$cnz max$cmax par $ph)"
	done <<EOF
$(box_values "$rec")
EOF
done <<EOF
$JOINED
EOF

if [ "$NMIN" -eq 0 ]; then
	echo "VERDICT: invalid_no_rowhist -- none of the joined judged boxes carries a non-modal slot, so no minority exists to place; the b696 instrument was never exercised and a shape cannot be reported"
	exit 1
fi

DISTINCT_SHAPES=$(printf '%s\n' $SHAPE_CLASSES | sort -u | tr '\n' ' ')
NCLASS=$(printf '%s\n' $SHAPE_CLASSES | sort -u | grep -c .)
if [ "$NCLASS" -ne 1 ]; then
	echo "SHAPE:$SHAPE_DETAIL"
	echo "VERDICT: partial_shape_mixed -- the minority slots do not agree on a shape class ($DISTINCT_SHAPES):$SHAPE_DETAIL . The row map was taken and the classes disagree, so no single shape is the answer"
	exit 1
fi
SHAPE=$(printf '%s\n' $SHAPE_CLASSES | head -1)
echo "SHAPE: $SHAPE --$SHAPE_DETAIL"

# ------------------------------------------------------- 12. the read order
#
# fo14's minority relative to its majority.  The majority is the band stream's
# 0xc0404040 or the arm-128 sweep band stream's 0xc0800000 (b695 measured the
# sweep registers as 0/0/623); any other majority is refused.  fo6 is the
# same-boot reference and must reproduce b695's reading: majority 0x40404040
# or 0x40800000, minority with B at a rail and R,G at the majority.
ORDER_CLASSES=""
ORDER_DETAIL=""
NORDER=0
REF_BAD=""
while IFS=' ' read -r tag prog seq phys; do
	[ "$tag" = "OK" ] || continue
	case " $JUDGED " in *" $prog "*) ;; *) continue ;; esac
	rec=$(hist_lookup "$seq" "$phys")
	[ -z "$rec" ] && continue
	slots=$(box_values "$rec")
	modal=$(printf '%s\n' "$slots" | sort -t: -k2 -nr | head -1)
	dwM=${modal%%:*}
	mA=$(( (dwM >> 24) & 0xff ))
	mR=$(( (dwM >> 16) & 0xff ))
	mG=$(( (dwM >> 8) & 0xff ))
	mB=$(( dwM & 0xff ))
	if [ "$prog" = "fo6" ]; then
		if [ "$dwM" != "0x40404040" ] && [ "$dwM" != "0x40800000" ]; then
			REF_BAD="$REF_BAD $prog/$seq majority $dwM"
			continue
		fi
		nn=0
		while IFS=: read -r dw cnt; do
			[ -z "$dw" ] && continue
			[ "$dw" = "$dwM" ] && continue
			nn=$((nn + 1))
			r=$(( (dw >> 16) & 0xff )); g=$(( (dw >> 8) & 0xff )); b=$(( dw & 0xff ))
			b_rail=0
			if [ "$b" != "$mB" ] && { [ "$b" -eq 0 ] || [ "$b" -eq 255 ]; }; then b_rail=1; fi
			if [ "$b_rail" -ne 1 ] || [ "$r" -ne "$mR" ] || [ "$g" -ne "$mG" ]; then
				REF_BAD="$REF_BAD $prog/$seq slot $dw (majority $dwM)"
			fi
		done <<EOF
$slots
EOF
		if [ "$nn" -eq 0 ]; then
			REF_BAD="$REF_BAD $prog/$seq flat"
		fi
		continue
	fi
	# fo14
	if [ "$dwM" != "0xc0404040" ] && [ "$dwM" != "0xc0800000" ]; then
		echo "VERDICT: partial_order_unexpected -- fo14 seq $seq majority is $dwM, neither the band stream's 0xc0404040 nor the sweep stream's 0xc0800000, so the box is not fo14's known state and its minority cannot be classified against a majority"
		exit 1
	fi
	nn=0
	while IFS=: read -r dw cnt; do
		[ -z "$dw" ] && continue
		[ "$dw" = "$dwM" ] && continue
		nn=$((nn + 1)); NORDER=$((NORDER + 1))
		r=$(( (dw >> 16) & 0xff )); g=$(( (dw >> 8) & 0xff )); b=$(( dw & 0xff ))
		sr=0; sg=0; sb=0; rr_=0; rb_=0
		[ "$r" -eq "$mR" ] && sr=1
		[ "$g" -eq "$mG" ] && sg=1
		[ "$b" -eq "$mB" ] && sb=1
		if [ "$sr" -eq 0 ] && { [ "$r" -eq 0 ] || [ "$r" -eq 255 ]; }; then rr_=1; fi
		if [ "$sb" -eq 0 ] && { [ "$b" -eq 0 ] || [ "$b" -eq 255 ]; }; then rb_=1; fi
		if [ "$sg" -eq 1 ] && [ "$rr_" -eq 1 ] && [ "$sb" -eq 1 ]; then cls="slot"
		elif [ "$sg" -eq 1 ] && [ "$rb_" -eq 1 ] && [ "$sr" -eq 1 ]; then cls="channel"
		elif [ "$sg" -eq 1 ] && [ "$rr_" -eq 1 ] && [ "$rb_" -eq 1 ]; then cls="both"
		else cls="other"; fi
		ORDER_CLASSES="$ORDER_CLASSES $cls"
		ORDER_DETAIL="$ORDER_DETAIL $prog/$seq $dw x$cnt $cls(majority $dwM)"
	done <<EOF
$slots
EOF
	if [ "$nn" -eq 0 ]; then
		ORDER_DETAIL="$ORDER_DETAIL $prog/$seq flat"
	fi
done <<EOF
$JOINED
EOF

if [ -n "$REF_BAD" ]; then
	echo "VERDICT: partial_reference_changed -- the fo6 reference did not reproduce b695's reading (majority 0x40404040 or 0x40800000, minority with B at a rail and R,G at the majority):$REF_BAD . The boot moved more than the program, so the fo14 reading cannot be attributed to the program swap"
	exit 1
fi

if [ "$NORDER" -eq 0 ]; then
	ORDER="none"
else
	if printf '%s\n' $ORDER_CLASSES | grep -q '^other$'; then
		echo "VERDICT: partial_order_unexpected -- a fo14 minority dword is not a rail on B or R with the other channels at the majority:$ORDER_DETAIL"
		exit 1
	fi
	NORD=$(printf '%s\n' $ORDER_CLASSES | sort -u | grep -c .)
	if [ "$NORD" -ne 1 ]; then
		echo "VERDICT: partial_order_inconsistent -- fo14's minority slots disagree on which channel rails:$ORDER_DETAIL"
		exit 1
	fi
	ORDER=$(printf '%s\n' $ORDER_CLASSES | head -1)
fi

# every program outside the judged set is listed, never classified
NOTJ=""
for name in $CYCLE; do
	case " $JUDGED " in *" $name "*) ;; *) NOTJ="$NOTJ $name" ;; esac
done
[ -n "$NOTJ" ] && echo "NOT JUDGED:$NOTJ (outside the 4-register footprint; run in the cycle, not classified)"

echo "ORDER: $ORDER --$ORDER_DETAIL"
case "$ORDER" in
slot)
	echo "VERDICT: pass_order_${ORDER}_shape_${SHAPE} -- the minority rail follows the INSTRUCTION SLOT: fo14's slot-0 read of r1.x (into R) is at the rail and its slot-2 read (into B) is at the majority, the mirror of b695's fo11, so the rail is the value r1.x has before the pipeline writes it and the later read sees the written value. The minority occupies a $SHAPE (shape: $SHAPE_DETAIL)"
	exit 0 ;;
channel)
	echo "VERDICT: pass_order_${ORDER}_shape_${SHAPE} -- the minority rail follows the CHANNEL B: swapping the two r1.x reads' slots left B at the rail and R at the majority, so the disagreement is in the B output channel (r0.x), not in the register read. The minority occupies a $SHAPE (shape: $SHAPE_DETAIL)"
	exit 0 ;;
both)
	echo "VERDICT: pass_order_${ORDER}_shape_${SHAPE} -- both r1.x reads rail in the minority fragments (B and R both off the majority), so the value of r1.x itself differs in those fragments and the two slots agree. The minority occupies a $SHAPE (shape: $SHAPE_DETAIL)"
	exit 0 ;;
none)
	echo "VERDICT: pass_order_${ORDER}_shape_${SHAPE} -- fo14 is flat (0xc0404040, no minority): moving the r1.x reads' slots removed the minority, so the minority belongs to the slot-0 read of r1.x. The fo6 reference still shows the minority, in a $SHAPE (shape: $SHAPE_DETAIL)"
	exit 0 ;;
esac
echo "VERDICT: partial_order_unexpected -- unclassifiable order state '$ORDER'"
exit 1
