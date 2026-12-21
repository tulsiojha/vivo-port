#!/bin/bash
# b700 verdict -- THE CONSTANT RESET (fo19: B,G,R <- c0.x = 1/1242 -> 0x00,
# no immediate), asking WHICH STATE the references' slot-0 byte is read from.
#
#   tools/b700-verdict.sh [TAG]        (default b700, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS.
#
# WHY b700 EXISTS.  b700 (docs/11 7.271) answered its own question: with
# fo18 writing B <- mov.f32f32 r0.x, 0.6 (0x99) the references read
# 0x40404099 / 0x60404099 -- the slot-0 byte follows the band's constant-B
# immediate (0x40 b696, 0x80 b697, 0xbf b698, 0x99 b700).  What that does
# NOT say is WHICH state the value is read from.  Two mechanisms fit every
# measurement so far:
#
#   (A) the previous draw's B OUTPUT.  The register file persists across
#       draws, the slot read returns the last draw's r0.x (the instruction's
#       regid is ignored: b678), and the constant-B probe was seen only
#       because its immediate IS its B output.
#   (B) a state the constant-B immediate writes.  The immediate reaches
#       slot 0 without passing through the B output channel.
#
# b700 replaces fo16 (slot 3, 1242x256) with fo19, the constant reset: its
# B, G and R are mov.f32f32 r0.{x,y,z}, c0.x -- the band's FS constant c0.x
# is kFsConst[0] = 1/1242 = 0x3a5310e7, which quantises to 0x00 -- and it
# has NO immediate.  It is the last draw before the next pass's fo6:
#
#   slot 0  fo6  @512  reference (B <- r1.x, G <- r2.x, R <- r3.x)
#   slot 1  fo7  @256  reference (r4, r5, r6)
#   slot 2  fo18 @512  fo6's G/R reads with B <- mov r0.x, 0.6 (0x99)
#   slot 3  fo19 @256  B,G,R <- mov r0.{x,y,z}, c0.x (1/1242 -> 0x00), A 0x78
#
#   fo19 majority 0x78000000 (B=G=R=0x00), flat      -> constc_flat
#   fo19 majority 0x78000000, single-channel rail    -> constc_rail
#   references' slot-0 byte == fo19's B byte (0x00)  -> ref_prevb  (mechanism A)
#   references' slot-0 byte == 0x99                  -> ref_imm    (mechanism B)
#   references' slot-0 byte == 0xbf / 0x80 / 0x40    -> ref_bf / ref_80 / ref_40
#   fo18/fo6 and fo19/fo7 minority maps              -> map_same / differs / na
#
# THE VERDICT TOKEN is
#   pass_constc_<flat|rail>_ref_<prevb|imm|bf|80|40>_map_<same|differs|na>
# (exit 0).  Every refusal exits 1 (or 2 for a missing encoder/log).
#
# PREDICTED (docs/11 7.272):
#   mechanism A -> pass_constc_flat_ref_prevb_map_na
#   mechanism B -> pass_constc_flat_ref_imm_map_na
# the token printed says which one was measured.
#
# PRECONDITIONS: closure before identity; every band draw's b700 witness line
# (`b700 CONSTC band WxH prog <name> hlsq1 0x.. XY 4->r1.x ZW 2->r0.z clip
# 0x.. hlsq3 0x.. fsfp N vsfp M swap S mrt0 R`) must carry the image's own
# constants, swap 0 for every program in b700's cycle, mrt0 0, and fo18/fo19
# must run at the same height as fo6/fo7; the encoding lines must name the
# registers/words ir3.py's table says (fo18's immediate words, fo19's six
# const-source dwords); every minority slot's row/col/parity sums must equal
# its histogram count.

set -u

TAG="${1:-b700}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b700"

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
if [ -z "$BUILD" ] && grep -aq 'b700 CONSTC' "$L"; then
	BUILD="$WANT"
fi
if [ -z "$BUILD" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture carries no build identity line that tools/ir3.py knows and no b700 CONSTC line, so no program table applies to it and its draws cannot be named"
	exit 1
fi
if [ "$BUILD" != "$WANT" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture identifies itself as $BUILD and this script judges $WANT only. $WANT's tokens describe $WANT's question, and a $BUILD capture does not contain that question's measurement"
	exit 1
fi

CYCLE=$(python3 "$IR3" cycle "$BUILD")
JUDGED="fo6 fo7 fo18 fo19"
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
SWAPS=$(python3 "$IR3" swap "$BUILD" 2>/dev/null || true)
IMM18=$(python3 "$IR3" words fo18 2>/dev/null | awk '{print $1}')
WRD18=$(python3 "$IR3" words fo18 2>/dev/null | awk '{print $2}')
if [ -z "$IMM18" ] || [ -z "$WRD18" ]; then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py words fo18 produced no dwords, so the constant-B instruction cannot be checked against the image"
	exit 2
fi
W19W=$(python3 "$IR3" words fo19 2>/dev/null | awk '{print $1, $2, $3, $4, $5, $6}')
if [ -z "$W19W" ]; then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py words fo19 produced no dwords, so the constant-reset instructions cannot be checked against the image"
	exit 2
fi

swap_of() {   # program -> expected COLOR_SWAP (0 unless ir3.py says otherwise)
	printf '%s\n' "$SWAPS" | awk -v p="$1" '$1 == p { print $2; exit }'
}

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

# ------------------------------------- 6. the b697 witness, the precondition
WLINES=$(grep -a 'b700 CONSTC band ' "$L")
NW=$(printf '%s\n' "$WLINES" | grep -c .)
NW=${NW:-0}
if [ "$NW" -eq 0 ]; then
	echo "VERDICT: invalid_no_isolate_witness -- the capture carries the b700 identity but no 'b700 CONSTC band WxH prog <name> ... swap S mrt0 R' witness line, so nothing says the band's stream carried the two probes or which swap the draw wrote; a reading from this boot would be about an unidentified stream"
	exit 1
fi

WH_BAD=""
WS_BAD=""
WH_H=""
SEEN=""
while IFS= read -r line; do
	[ -z "$line" ] && continue
	rest=${line#*b700 CONSTC band }
	# shellcheck disable=SC2086
	set -- $rest
	if [ "$#" -lt 21 ]; then
		echo "VERDICT: invalid_no_isolate_witness -- a 'b700 CONSTC band' line has only $# fields, not the 21 the witness prints, so the values the stream carried are not in the capture"
		exit 1
	fi
	wh="$1"; k1="$2"; prog="$3"; k2="$4"; hlsq1="$5"; k3="$6"; k4="$7"
	k5="$8"; k6="$9"; k7="${10}"; clip="${11}"; k8="${12}"; hlsq3="${13}"
	k9="${14}"; fsfp="${15}"; k10="${16}"; vsfp="${17}"; k11="${18}"
	swap="${19}"; k12="${20}"; mrt0="${21}"
	if [ "$k1" != "prog" ] || [ "$k2" != "hlsq1" ] || [ "$k3" != "XY" ] ||
	   [ "$k4" != "4->r1.x" ] || [ "$k5" != "ZW" ] || [ "$k6" != "2->r0.z" ] ||
	   [ "$k7" != "clip" ] || [ "$k8" != "hlsq3" ] || [ "$k9" != "fsfp" ] ||
	   [ "$k10" != "vsfp" ] || [ "$k11" != "swap" ] || [ "$k12" != "mrt0" ]; then
		echo "VERDICT: invalid_no_isolate_witness -- a 'b700 CONSTC band' line is present but its fields do not parse (keywords: $k1 $k2 $k3 $k4 $k5 $k6 $k7 $k8 $k9 $k10 $k11 $k12), so the values the stream carried are not in the capture"
		exit 1
	fi
	if [ "$hlsq1 $clip $hlsq3" != "$WH1 $WCLIP $WH3" ]; then
		echo "VERDICT: invalid_isolate_not_carried -- the witness line reports hlsq1/clip/hlsq3 = $hlsq1 $clip $hlsq3 but the image's own constants are $WH1 $WCLIP $WH3, so the stream did not carry b700's coordinate stream"
		exit 1
	fi
	if [ "$fsfp $vsfp" != "$WFSP $WVFP" ]; then
		echo "VERDICT: invalid_isolate_not_carried -- the witness line reports fsfp/vsfp = $fsfp/$vsfp but this build's footprint is $WFSP/$WVFP, so the SP was not told the program's register count"
		exit 1
	fi
	if [ "$mrt0" != "0" ]; then
		echo "VERDICT: invalid_isolate_not_carried -- the witness line reports SP_FS_MRT[0].REGID = $mrt0, not 0 (r0), so the colour is not being read from the register the programs write"
		exit 1
	fi
	short="${prog#ca_uber_fragment_lp0_cp0_}"
	case " $CYCLE " in
	*" $short "*) ;;
	*)
		echo "VERDICT: invalid_isolate_not_carried -- the witness names prog $short, which is not in b700's cycle ($CYCLE), so the line describes a draw this build did not select"
		exit 1 ;;
	esac
	ws=$(swap_of "$short"); ws=${ws:-0}
	if [ "$swap" != "$ws" ]; then
		echo "VERDICT: invalid_swap_not_carried -- the witness line for $short reports COLOR_SWAP = $swap but $short's draw must write $ws; the probe's one variable is the swap and it is not the value the stream carried"
		exit 1
	fi
	h="${wh#*x}"
	case "$short" in
	fo6)  H6="$h" ;;
	fo7)  H7="$h" ;;
	fo18) H18="$h" ;;
	fo19) H19="$h" ;;
	esac
	case " $SEEN " in *" $short "*) ;; *) SEEN="$SEEN $short" ;; esac
done <<EOF
$WLINES
EOF

for p in $JUDGED; do
	case " $SEEN " in
	*" $p "*) ;;
	*)
		echo "VERDICT: invalid_no_isolate_witness -- the capture carries no b700 witness line for $p, so that program's draw was never shown to carry the probe's stream"
		exit 1 ;;
	esac
done
if [ "$H18" != "$H6" ] || [ "$H19" != "$H7" ]; then
	echo "VERDICT: invalid_not_same_height -- fo18 ran at height ${H18:-?} against fo6 at ${H6:-?}, fo19 at ${H19:-?} against fo7 at ${H7:-?}: the probes are judged against same-height references (the minority map is a function of the band height) and this boot did not run them at the same height"
	exit 1
fi

# ------------------------------------------- 7. the encoding, from the log itself
BADENC=""
BADCAT=""
NENC=0
while read -r name mark rb rg rr; do
	[ -z "$name" ] && continue
	if [ "$name" = "fo19" ]; then
		line=$(grep -a "b700 CONSTC [0-9][0-9]*x[0-9][0-9]* prog ca_uber_fragment_lp0_cp0_fo19 " "$L" | head -1)
		if [ -z "$line" ]; then
			continue
		fi
		NENC=$((NENC + 1))
		got=$(printf '%s\n' "$line" | sed -n 's/.*B \(0x[0-9a-f]*\)\/\(0x[0-9a-f]*\) G \(0x[0-9a-f]*\)\/\(0x[0-9a-f]*\) R \(0x[0-9a-f]*\)\/\(0x[0-9a-f]*\).*/\1 \2 \3 \4 \5 \6/p')
		if [ "$got" != "$W19W" ]; then
			BADENC="$BADENC $name(expected words $W19W, log '${got:-none}')"
		fi
		continue
	fi
	if [ "$name" = "fo18" ]; then
		line=$(grep -a "b699 CONSTB .*prog ca_uber_fragment_lp0_cp0_fo18 " "$L" | head -1)
		if [ -z "$line" ]; then
			continue
		fi
		NENC=$((NENC + 1))
		got=$(printf '%s\n' "$line" | sed -n 's/.*B imm \(0x[0-9a-f]*\) word \(0x[0-9a-f]*\) G r\([0-9]*\)\.\([xyzw]\) R r\([0-9]*\)\.\([xyzw]\).*/\1 \2 \3\4 \5\6/p')
		if [ "$got" != "$IMM18 $WRD18 ${rg}x ${rr}x" ]; then
			BADENC="$BADENC $name(expected B imm $IMM18 word $WRD18 G r${rg}.x R r${rr}.x, log '${got:-none}')"
		fi
		continue
	fi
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
	echo "VERDICT: partial_no_encoding_evidence -- the band ran but no 'b674 BAND ... -> B r? G r? R r?' or 'b699 CONSTB' line exists, so the words that ran cannot be tied to the registers they name"
	exit 1
fi

# ------------------------------------- 8. the box, the join and the bbox
HIST=$(grep -a ': surface histogram:' "$L" | sed -n 's/.*: [a-z]* histogram: \([0-9]*\) distinct in \([0-9]*\) changed -- \(.*\) other \([0-9]*\) seq \([0-9]*\) box \([0-9]*\) tgt \(0x[0-9a-f]*\) mark \([0-9]*\)$/\5|\1|\2|\3|\4|\6|\7|\8/p' | sed 's/ x/:/g')
BBOX=$(grep -a 'bbox seq ' "$L" | sed -n 's/.*: [a-z]* bbox seq \([0-9]*\) -- \(.*\)$/\1|\2/p')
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
#
# fo6, fo7 and fo18 write their marker into r0.w, which WZYX puts in byte 3,
# so every dword of their box carries the program's marker byte at the top.
# fo16 is the draw whose COLOR_SWAP is 3: its marker (r0.w = 0xe0) is in
# byte 0 when the swap is applied and in byte 3 when the field is inert, and
# its minority rail may replace the marker byte when the rail is on r0.w.
# fo16 is therefore checked by its own rule: the majority must be one of the
# two known forms and every minority must be that majority with one byte
# replaced by 0x00 or 0xff.
BADVAL=""
MK=""
for name in $JUDGED; do
	line=$(printf '%s\n' "$JOINED" | awk -v p="$name" '$1 == "OK" && $2 == p { print $3, $4; exit }')
	[ -z "$line" ] && continue
	set -- $line
	rec=$(hist_lookup "$1" "$2")
	[ -z "$rec" ] && continue
	wantmark=$(printf '%s\n' "$READS" | awk -v p="$name" '$1 == p { print $2 }')
	dom=""
	domc=0
	bad=0
	while IFS=: read -r dw c; do
		[ -z "$dw" ] && continue
		if [ "$c" -gt "$domc" ]; then
			domc=$c
			dom=$dw
		fi
		if [ "$(( (dw >> 24) & 0xff ))" != "$((wantmark))" ]; then
			bad=1
		fi
	done <<EOF
$(box_values "$rec")
EOF
	if [ "$bad" -ne 0 ]; then
		BADVAL="$BADVAL $name(expected marker $wantmark in every dword, box is '$(printf '%s' "$rec" | cut -d'|' -f4)')"
	fi
	if [ -n "$dom" ]; then
		MK="$MK $(((dom >> 24) & 0xff)) $name
"
	fi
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

# The maps: one line per minority slot, `prog|seq|maj|rail|rows|cols|par`.
# Every minority slot must have rows/cols/par whose sums equal its histogram
# count, else the map is incomplete and the boot is refused.
MAPS=""
NMIN=0
while IFS=' ' read -r tag prog seq phys; do
	[ "$tag" = "OK" ] || continue
	rec=$(hist_lookup "$seq" "$phys")
	[ -z "$rec" ] && continue
	modal=$(box_values "$rec" | sort -t: -k2 -nr | head -1)
	dwM=${modal%%:*}
	[ -z "$dwM" ] && continue
	while IFS=: read -r dw cnt; do
		[ -z "$dw" ] && continue
		[ "$dw" = "$dwM" ] && continue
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
		set -- $rs; rsum=$1
		set -- $cs; csum=$1
		ps=$(printf '%s' "$ph" | awk -F'|' '{ print $1 + $2 + $3 + $4 }')
		if [ "$rsum" -ne "$cnt" ] || [ "$csum" -ne "$cnt" ] || [ "$ps" -ne "$cnt" ]; then
			echo "VERDICT: invalid_rowhist_mismatch -- $prog seq $seq slot $dw: histogram count $cnt but rows sum $rsum, cols sum $csum, par sum $ps -- the map and the count disagree, so neither can be trusted"
			exit 1
		fi
		# the byte that differs from the modal dword, as the rail label
		rail=0
		b0=$((dw & 255)); m0=$((dwM & 255))
		b1=$(((dw >> 8) & 255)); m1=$(((dwM >> 8) & 255))
		b2=$(((dw >> 16) & 255)); m2=$(((dwM >> 16) & 255))
		b3=$(((dw >> 24) & 255)); m3=$(((dwM >> 24) & 255))
		if [ "$b0" -ne "$m0" ]; then rail=$b0
		elif [ "$b1" -ne "$m1" ]; then rail=$b1
		elif [ "$b2" -ne "$m2" ]; then rail=$b2
		elif [ "$b3" -ne "$m3" ]; then rail=$b3
		fi
		MAPS="$MAPS
$prog|$seq|$dwM|$rail|$rh|$ch|$ph"
	done <<EOF
$(box_values "$rec")
EOF
done <<EOF
$JOINED
EOF

if [ "$NMIN" -eq 0 ]; then
	echo "VERDICT: invalid_no_rowhist -- none of the joined boxes carries a non-modal slot, so no minority exists to place; the references alone should carry one and a boot with none has lost the b696 state"
	exit 1
fi

mapset() {   # $1 = prog, $2 = optional majority dword -> sorted rail|rows|cols|par
	printf '%s\n' "$MAPS" | awk -F'|' -v p="$1" -v m="${2:-}" \
	    '$1 == p && (m == "" || $3 == m) { print $4"|"$5"|"$6"|"$7 }' | sort -u
}

# ------------------------------------------------------- 12. the classification
#
# Reference readings (b696-b699): fo6 majority 0x40404040 (band) or 0x40800000
# (the arm sweep stream), fo7 0x60404040 or 0x60800000, each with the B
# channel (byte 0) at a rail in the minority and R/G at the majority.  b700
# adds the state 0x00: if the references follow fo19's B output (c0.x =
# 1/1242 -> 0x00) their slot-0 byte is 0x00 and the 0x00-rail fragments merge
# into the majority (the sweep boxes 0x40800000/0x60800000 are exactly that
# shape: 3952+144 at 512, 3943+153 at 256).
rail0_kind() {   # $1 = modal dword, $2 = "dword:count ..." -> ok|flat|bad:<slots>
	local dwM="$1" slots="$2" m0 m1 m2 m3 nn=0 bad=""
	m0=$((dwM & 255)); m1=$(((dwM >> 8) & 255))
	m2=$(((dwM >> 16) & 255)); m3=$(((dwM >> 24) & 255))
	while IFS=: read -r dw cnt; do
		[ -z "$dw" ] && continue
		[ "$dw" = "$dwM" ] && continue
		nn=$((nn + 1))
		b0=$((dw & 255)); b1=$(((dw >> 8) & 255))
		b2=$(((dw >> 16) & 255)); b3=$(((dw >> 24) & 255))
		if [ "$b0" -ne "$m0" ] && { [ "$b0" -eq 0 ] || [ "$b0" -eq 255 ]; } &&
		   [ "$b1" -eq "$m1" ] && [ "$b2" -eq "$m2" ] && [ "$b3" -eq "$m3" ]; then
			:
		else
			bad="$bad $dw"
		fi
	done <<EOF
$slots
EOF
	if [ "$nn" -eq 0 ]; then echo flat; return; fi
	if [ -n "$bad" ]; then echo "bad:$bad"; return; fi
	echo ok
}

fo19_kind() {   # $1 = modal dword, $2 = slots -> flat|rail|bad:<slots>
	local dwM="$1" slots="$2" m0 m1 m2 m3 nn=0 bad=""
	m0=$((dwM & 255)); m1=$(((dwM >> 8) & 255))
	m2=$(((dwM >> 16) & 255)); m3=$(((dwM >> 24) & 255))
	while IFS=: read -r dw cnt; do
		[ -z "$dw" ] && continue
		[ "$dw" = "$dwM" ] && continue
		nn=$((nn + 1))
		b0=$((dw & 255)); b1=$(((dw >> 8) & 255))
		b2=$(((dw >> 16) & 255)); b3=$(((dw >> 24) & 255))
		nchg=0
		[ "$b0" -ne "$m0" ] && nchg=$((nchg + 1))
		[ "$b1" -ne "$m1" ] && nchg=$((nchg + 1))
		[ "$b2" -ne "$m2" ] && nchg=$((nchg + 1))
		if [ "$b3" -eq "$m3" ] && [ "$nchg" -eq 1 ] &&
		   { [ "$b0" -eq 0 ] || [ "$b0" -eq 255 ]; } &&
		   { [ "$b1" -eq 0 ] || [ "$b1" -eq 255 ]; } &&
		   { [ "$b2" -eq 0 ] || [ "$b2" -eq 255 ]; }; then
			:
		else
			bad="$bad $dw"
		fi
	done <<EOF
$slots
EOF
	if [ -n "$bad" ]; then echo "bad:$bad"; return; fi
	if [ "$nn" -eq 0 ]; then echo flat; return; fi
	echo rail
}

REF_BAD=""
C18=""
D18=""
C19=""
D19=""
F6B=""
F6MAJ=""
F7B=""
F7MAJ=""
B19=""
F19MAJ=""
while IFS=' ' read -r tag prog seq phys; do
	[ "$tag" = "OK" ] || continue
	rec=$(hist_lookup "$seq" "$phys")
	[ -z "$rec" ] && continue
	slots=$(box_values "$rec")
	modal=$(printf '%s\n' "$slots" | sort -t: -k2 -nr | head -1)
	dwM=${modal%%:*}
	[ -z "$dwM" ] && continue
	case "$prog" in
	fo6)
		# b700: the reference is accepted in the named states of the
		# slot-0 (FRAGCOORD) byte -- 0x40 (b696), 0x80 (b697), 0xbf (b698),
		# 0x99 (b699), 0x00 (fo19's B output, the mechanism-A prediction)
		# -- R/G 0x40, A the 0x40 marker.  The sweep forms stay accepted
		# for a joined sweep box.
		case "$dwM" in
		0x40404040|0x40404080|0x404040bf|0x40404099|0x40404000|0x40800000) ;;
		*) REF_BAD="$REF_BAD fo6/$seq majority $dwM"; continue ;;
		esac
		k=$(rail0_kind "$dwM" "$slots")
		if [ "$k" != "ok" ]; then
			# a reference whose slot-0 byte is 0x00 may merge its
			# 0x00-rail fragments into the majority; flat is then the
			# same structure with the minority absorbed.
			if [ "$k" != "flat" ] || [ $((dwM & 255)) -ne 0 ]; then
				REF_BAD="$REF_BAD fo6/$seq minority($k) (majority $dwM)"
			fi
		fi
		case "$dwM" in
		0x40404040|0x40404080|0x404040bf|0x40404099|0x40404000)
			F6B=$((dwM & 255))
			F6MAJ="$dwM" ;;
		esac
		;;
	fo7)
		case "$dwM" in
		0x60404040|0x60404080|0x604040bf|0x60404099|0x60404000|0x60800000) ;;
		*) REF_BAD="$REF_BAD fo7/$seq majority $dwM"; continue ;;
		esac
		k=$(rail0_kind "$dwM" "$slots")
		if [ "$k" != "ok" ]; then
			if [ "$k" != "flat" ] || [ $((dwM & 255)) -ne 0 ]; then
				REF_BAD="$REF_BAD fo7/$seq minority($k) (majority $dwM)"
			fi
		fi
		case "$dwM" in
		0x60404040|0x60404080|0x604040bf|0x60404099|0x60404000)
			F7B=$((dwM & 255))
			F7MAJ="$dwM" ;;
		esac
		;;
	fo18)
		# the constant-B probe: B is the immediate 0.6 -> 0x99 (153/255
		# exactly).  Unchanged from b699: the majority alone proves the
		# immediate was written, and the G/R bytes are fo6's reads.
		if [ "$dwM" != "0x50404099" ]; then
			C18="unexpected"
			D18="$D18 $prog/$seq majority $dwM"
			continue
		fi
		if [ -n "$F6B" ]; then
			b1=$(((dwM >> 8) & 255)); b2=$(((dwM >> 16) & 255))
			if [ "$b1" -ne 64 ] || [ "$b2" -ne 64 ]; then
				C18="unexpected"
				D18="$D18 $prog/$seq G/R bytes $b2/$b1 not the reference's 0x40/0x40"
				continue
			fi
		fi
		k=$(rail0_kind "$dwM" "$slots")
		case "$k" in
		ok) c="rail" ;;
		flat) c="flat" ;;
		*) c="unexpected" ;;
		esac
		if [ "$C18" = "unexpected" ]; then
			continue
		fi
		if [ -n "$C18" ] && [ "$C18" != "$c" ]; then
			D18="$D18 $prog/$seq class $c vs $C18"
			C18="unexpected"
			continue
		fi
		C18="$c"
		D18="$D18 $prog/$seq $c($k) (majority $dwM)"
		;;
	fo19)
		# b700: the constant reset.  B, G and R all read c0.x (1/1242
		# -> 0x00), so the majority must be 0x78bbbbbb with the three
		# channel bytes equal; the pre-registered value is 0x78000000.
		mb0=$((dwM & 255)); mb1=$(((dwM >> 8) & 255))
		mb2=$(((dwM >> 16) & 255)); mb3=$(((dwM >> 24) & 255))
		if [ "$mb3" -ne 120 ] || [ "$mb0" -ne "$mb1" ] ||
		   [ "$mb1" -ne "$mb2" ]; then
			C19="unexpected"
			D19="$D19 $prog/$seq majority $dwM (not 0x78bbbbbb with B=G=R)"
			continue
		fi
		B19=$mb0
		F19MAJ="$dwM"
		k=$(fo19_kind "$dwM" "$slots")
		case "$k" in
		rail) c="rail" ;;
		flat) c="flat" ;;
		*) c="unexpected" ;;
		esac
		if [ "$C19" = "unexpected" ]; then
			continue
		fi
		if [ -n "$C19" ] && [ "$C19" != "$c" ]; then
			D19="$D19 $prog/$seq class $c vs $C19"
			C19="unexpected"
			continue
		fi
		C19="$c"
		D19="$D19 $prog/$seq $c($k) (majority $dwM)"
		;;
	esac
done <<EOF
$JOINED
EOF

if [ -n "$REF_BAD" ]; then
	echo "VERDICT: partial_reference_changed -- a same-height reference is not in one of the named states (fo6: majority 0x40404040/0x40404080/0x404040bf/0x40404099/0x40404000, R/G 0x40, minority a byte-0 rail with R/G at the majority; fo7: 0x60404040/0x60404080/0x604040bf/0x60404099/0x60404000 likewise):$REF_BAD . The boot moved the references somewhere the prediction does not name, so a probe reading cannot be attributed to the probe"
	exit 1
fi
if [ -z "$F6B" ] || [ -z "$F7B" ]; then
	echo "VERDICT: partial_reference_changed -- the joined boxes carry no band fo6/fo7 reference majority (F6B='${F6B:-?}' F7B='${F7B:-?}'), so the probes have no same-boot reference to be judged against"
	exit 1
fi
if [ "$F6B" -ne "$F7B" ]; then
	echo "VERDICT: partial_reference_changed -- the two references disagree on the slot-0 byte in this boot: fo6 $F6MAJ, fo7 $F7MAJ. A probe reading cannot be attributed to a state the references do not share"
	exit 1
fi
if [ -z "$B19" ]; then
	echo "VERDICT: partial_constc_unexpected -- the joined boxes carry no fo19 majority, so the probe's own output is not in the capture"
	exit 1
fi
if [ "$C18" = "unexpected" ]; then
	echo "VERDICT: partial_constb_unexpected -- fo18's box is neither flat at 0x50404099 nor a byte-0 rail minority on that majority:$D18 . The constant-B probe is not in a state the prediction names, so the state it writes cannot be confirmed from it"
	exit 1
fi
if [ "$C19" = "unexpected" ]; then
	echo "VERDICT: partial_constc_unexpected -- fo19's box is neither flat at 0x78bbbbbb (B=G=R) nor a single-channel rail minority on it:$D19 . The constant-reset probe is not in a state the prediction names, so the question cannot be answered from it"
	exit 1
fi
# The reference state is the ANSWER of b700, not a refusal: name it.
if [ "$F6B" -eq "$B19" ]; then
	REFSTATE="prevb"
elif [ "$F6B" -eq 153 ]; then
	REFSTATE="imm"
elif [ "$F6B" -eq 191 ]; then
	REFSTATE="bf"
elif [ "$F6B" -eq 128 ]; then
	REFSTATE="80"
elif [ "$F6B" -eq 64 ]; then
	REFSTATE="40"
else
	REFSTATE="unexpected"
fi
if [ "$REFSTATE" = "unexpected" ]; then
	echo "VERDICT: partial_reference_changed -- the references agree on slot-0 byte $(printf '0x%02x' "$F6B"), which is neither fo19's B output ($(printf '0x%02x' "$B19")) nor fo18's immediate 0x99 nor 0xbf/0x80/0x40"
	exit 1
fi

# ------------------------------------------------------- 13. the map equality
MAP=""
CMP18="na"
CMP19="na"
if [ "$C18" = "rail" ]; then
	if [ "$(mapset fo18)" = "$(mapset fo6 "$F6MAJ")" ]; then
		CMP18="same"
	else
		CMP18="differs"
	fi
fi
if [ "$C19" = "rail" ]; then
	if [ "$(mapset fo19)" = "$(mapset fo7 "$F7MAJ")" ]; then
		CMP19="same"
	else
		CMP19="differs"
	fi
fi
if [ "$CMP18" = "differs" ] || [ "$CMP19" = "differs" ]; then
	MAP="differs"
elif [ "$CMP18" = "na" ] && [ "$CMP19" = "na" ]; then
	MAP="na"
else
	MAP="same"
fi

echo "REFS: fo6 $F6MAJ (slot-0 byte $(printf '0x%02x' "$F6B")), fo7 $F7MAJ (slot-0 byte $(printf '0x%02x' "$F7B")) -- reference state $REFSTATE"
echo "CONSTC: $C19 (fo19 majority $F19MAJ, B byte $(printf '0x%02x' "$B19")) --$D19"
echo "CONSTB: $C18 --$D18"
echo "MAP: fo18/fo6 $CMP18, fo19/fo7 $CMP19 -> $MAP"

case "$C19" in
flat)
	CONSTC_MSG="fo19 is flat at $F19MAJ: B, G and R all read c0.x (1/1242 -> 0x00) in all 4096 fragments and no rail is present" ;;
rail)
	CONSTC_MSG="fo19 carries a single-channel rail minority on $F19MAJ: the constant-source read rails in the same fragment set as the register reads" ;;
esac
case "$REFSTATE" in
prevb)
	REF_MSG="the references read $(printf '0x%02x' "$F6B") (fo6 $F6MAJ, fo7 $F7MAJ), which is fo19's B output, not fo18's immediate (0x99): the slot-0 byte FOLLOWS the previous draw's B output -- mechanism A (the slot-0 read returns the last draw's B output, so the constant-B probe was seen only because its immediate IS its B output)" ;;
imm)
	REF_MSG="the references stay at 0x99 (fo6 $F6MAJ, fo7 $F7MAJ) although the last draw before them (fo19) outputs B = $(printf '0x%02x' "$B19"): the slot-0 byte does NOT follow the previous draw's B output -- mechanism B (the constant-B immediate writes a state the references read)" ;;
bf)
	REF_MSG="the references read 0xbf (fo6 $F6MAJ, fo7 $F7MAJ): neither fo19's B output ($(printf '0x%02x' "$B19")) nor fo18's immediate (0x99)" ;;
80)
	REF_MSG="the references read 0x80 (fo6 $F6MAJ, fo7 $F7MAJ): neither fo19's B output ($(printf '0x%02x' "$B19")) nor fo18's immediate (0x99)" ;;
40)
	REF_MSG="the references read 0x40 (fo6 $F6MAJ, fo7 $F7MAJ): neither fo19's B output ($(printf '0x%02x' "$B19")) nor fo18's immediate (0x99)" ;;
esac
case "$MAP" in
same)
	MAP_MSG="the minority quad maps equal the same-height references literally (rows, cols and parity per rail), so the railing fragment set is still a function of the band height alone" ;;
differs)
	MAP_MSG="the minority quad maps DIFFER from the same-height references (fo18/fo6 $CMP18, fo19/fo7 $CMP19): the railing fragment set moved with the program, so it is not a function of the band height alone" ;;
na)
	MAP_MSG="no map to compare: neither probe produced a minority" ;;
esac

echo "VERDICT: pass_constc_${C19}_ref_${REFSTATE}_map_${MAP} -- $CONSTC_MSG. $REF_MSG. $MAP_MSG"
exit 0
