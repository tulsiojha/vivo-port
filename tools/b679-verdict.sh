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
# ==========================================================================
# THREE THINGS THIS SCRIPT GOT WRONG, AND WHY THEY ARE FIXED HERE.
#
# b679's own fixture suite caught the first two before the boot; the third was
# caught by reading the capture against the driver's own print statements.
#
# 1. IT READ ONE DWORD AND CALLED IT THE MEASUREMENT.
#    The histogram line carries four (dword, count) pairs, and the old script
#    took the most common one and threw the rest away. b679's control box is
#    `4 distinct in 4096 -- 0xa0000000 x3923 0xa0ff0000 x163`. The modal dword
#    says every channel is zero; 163 fragments in the SAME box have B = 0x00
#    and R = 0xff. The modal value was hiding the only per-fragment evidence in
#    the capture. Every test below now runs over all four slots, weighted by
#    their counts. This is the "a count criterion needs a content check" rule
#    applied to the instrument that produces the counts.
#
# 2. THE GUARD ORDER MADE THREE GUARDS UNREACHABLE.
#    The rail guard was placed before the no-op and premise guards, so a dword
#    that should have produced `invalid_mov_noop` produced `invalid_cat1_rail`
#    instead. The specific diagnosis has to be tested before the general one.
#
# 3. THE JOIN DID NOT CHECK THE TARGET ADDRESS.
#    A band draw and its histogram were paired on a sequence number alone. The
#    sequence number IS the same counter on both lines -- b679's capture matches
#    8 of its 10 band draws exactly -- but the two that miss are the whole
#    discriminator, and a marker byte cannot stand in for the missing key:
#    a control draw and a band draw run the SAME program, so both carry the
#    same marker. The capture also holds histograms for two different targets
#    (0x95a6c000 and 0x978f6000) in one boot. The join is now
#    (sequence, target, box) and a candidate that disagrees on any of the three
#    is not a candidate.
#
# THE MISSING TWO ARE A DRIVER DEFECT, AND IT IS NAMED HERE SO IT CANNOT BE
# MISREAD AS A MEASUREMENT. 0xb0 was never added to kOp2DiagMarkers, so the
# histogram gate (draw ordinal < 10, client quad, or a registered marker byte)
# never let fo12's box through after the first ten draws. The discriminator was
# measured in ONE of its three draws, and every verdict below says so.
#
# ==========================================================================
# WHAT b679 ASKS.
#
# b678 established that cat2's SRC1 regid does not select a register: fo11 read
# r1, r3, r1 into B, G, R and returned B = 0x00, R = 0x40 -- both instructions
# naming r1, so an honoured field forces B == R and they differed. b679 asks the
# same question through cat1, whose source FORM lives in bits 53:54 of the high
# dword instead of in a 16-bit multisrc marker.
#
# The equality test is unchanged and is still sound in one direction: if the
# field were honoured, B and R are the same instruction on the same register
# and CANNOT differ, so B != R is proof of ignoring. The converse is the weak
# direction, and that is what the rails are about.
#
# `mov` is a BIT COPY where `mul` was scaled by c1.x = 1/1242, so the values are
# unscaled and anything at or above 1.0 saturates to 0xff while anything below
# ~0.002 floors to 0x00. The PASS window is 0.002 < value < 1.0, which is EMPTY
# for an integer-valued register. So a pairing at a rail is refused:
#
#   invalid_cat1_zero_rail        every paired dword is 0x??00??00
#   invalid_cat1_saturated_pair   every paired dword is 0x??ff00ff
#   invalid_cat1_rail             paired, but at both rails
#
# Each of those REFUSES rather than concluding. The asymmetry is deliberate and
# worth stating: the NEGATIVE needs one unpaired dword out of 4096, while the
# PASS needs all 4096 paired and at least one of them off both rails. A cheap
# negative and an expensive pass is the right shape for a test whose failure
# mode is "the instrument cannot see".
#
# A missing histogram is NEVER read as a constant, and an empty join is never
# read as a zero dword.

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

# ------------------------------------- 4b. did every band attempt get submitted?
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

# ------------------------------------- 7. the box, and the join that finds it
#
# The record is:  seq | distinct | seen | pairs | other | box | tgt
# `pairs` is "0xdw:count" per slot, count > 0 only.
HIST=$(grep -a ': surface histogram:' "$L" | sed -n 's/.*: surface histogram: \([0-9]*\) distinct in \([0-9]*\) changed dwords -- \(.*\) other \([0-9]*\) r0 .* seq \([0-9]*\) box \([0-9]*\) stride \([0-9]*\) tgt \(0x[0-9a-f]*\).*/\5|\1|\2|\3|\4|\6|\8/p' | sed 's/ x/:/g')
if [ -z "$HIST" ]; then
	echo "VERDICT: partial_no_histogram -- the capture contains no 'surface histogram:' line at all, so nothing was measured; a missing histogram is not a constant reading"
	exit 1
fi

# Every dword in the box, with its count. Nothing is collapsed to a modal value.
box_values() {   # $1 = record
	printf '%s\n' "$1" | cut -d'|' -f4 | tr ' ' '\n' | awk -F: 'NF == 2 && $1 != "" && $2 + 0 > 0'
}

# box_scan RECORD -> "unpaired mid rail0 rail255 allzero allsat total distinct"
#
# `unpaired` counts dwords whose B and R bytes differ, i.e. the fragments that
# settle the question on their own. `mid` counts paired dwords off both rails,
# which are the only ones a PASS may rest on.
box_scan() {
	local dw c n b g r
	local unpaired=0 mid=0 rail0=0 rail255=0 az=0 as=0 total=0
	while IFS=: read -r dw c; do
		[ -z "$dw" ] && continue
		n=$((dw)); b=$(( n & 0xff )); g=$(( (n >> 8) & 0xff )); r=$(( (n >> 16) & 0xff ))
		total=$((total + c))
		if [ "$b" -eq "$r" ]; then
			if [ "$b" -eq 0 ]; then rail0=$((rail0 + c))
			elif [ "$b" -eq 255 ]; then rail255=$((rail255 + c))
			else mid=$((mid + c)); fi
		else
			unpaired=$((unpaired + c))
		fi
		if [ "$b" -eq 0 ] && [ "$g" -eq 0 ] && [ "$r" -eq 0 ]; then az=$((az + c)); fi
		if [ "$b" -eq 255 ] && [ "$g" -eq 255 ] && [ "$r" -eq 255 ]; then as=$((as + c)); fi
	done <<EOF
$(box_values "$1")
EOF
	echo "$unpaired $mid $rail0 $rail255 $az $as $total $(printf '%s' "$1" | cut -d'|' -f2)"
}

# A candidate is a histogram with the band draw's sequence number, the band
# draw's TARGET and the measurement box. The target is the field that makes
# this a key: b679's capture holds histograms for 0x95a6c000 and 0x978f6000 in
# one boot, and the sequence number alone would pair a draw with the wrong one.
hist_lookup() {  # $1 = seq, $2 = tgt
	printf '%s\n' "$HIST" | awk -F'|' -v s="$1" -v t="$2" '$1 == s && $7 == t && $6 == 64 { print; exit }'
}

BANDS=$(printf '%s\n' "$BAND" | sed -n 's/.*phys \(0x[0-9a-f]*\) landed \([0-9]*\) changed \([0-9]*\)\/[0-9]* .*seq \([0-9]*\)\.\.\([0-9]*\) prog ca_uber_fragment_lp0_cp0_\([a-z0-9]*\).*/\4 \5 \6 \2 \3 \1/p')

JOINED=""
NMISS=0
while IFS=' ' read -r s0 s1 prog landed changed phys; do
	[ -z "${prog:-}" ] && continue
	[ "$landed" = "4" ] || continue
	want=$((s1 - 1))
	rec=$(hist_lookup "$want" "$phys")
	if [ -z "$rec" ]; then
		JOINED="$JOINED
MISSING $prog $want $phys"
		NMISS=$((NMISS + 1))
		continue
	fi
	JOINED="$JOINED
OK $prog $want $phys"
done <<EOF
$BANDS
EOF

# MISSING IS NOT FATAL BY ITSELF, BUT IT IS NEVER SILENT. A draw that retired
# with a full box but has no histogram at its own sequence and target is a
# measurement that does not exist; the coverage test below refuses if that
# leaves a program with no attributed box at all. The count is carried into the
# verdict text so a 1-of-3 reading can never be reported as a 3-of-3 one.
#
# b679's two fo12 draws are exactly this case: 0xb0 was never added to
# kOp2DiagMarkers, so the histogram gate (draw ordinal < 10, client quad, or a
# registered marker byte) never let fo12's box through after the first ten
# draws. The discriminator was measured in ONE of its three draws.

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
while IFS='|' read -r seq distinct seen pairs other box tgt; do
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
$(box_values "$seq|0|0|$pairs|0|$box|$tgt")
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
# EVERY dword in the box, not the most common one. A box that is mostly the
# named program's colour with a minority of another program's dword is a box
# this boot cannot attribute, and the modal check could not see it.
#
# THE DUPLICATE TEST USES THE OBSERVED MARKER, NOT THE TABLE'S. The first
# version of this rewrite keyed it on the expected marker, which made it
# vacuous: the table's markers are unique by construction, so the test could
# never fire. It keys on the box's DOMINANT observed marker now, which is what
# "two different programs produced the same marker byte" actually means.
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

# how many of the discriminator's own draws were measured, for the verdict text
DN=$(printf '%s\n' "$JOINED" | awk -v p="$DISC" '$1 == "OK" && $2 == p' | grep -c .)
DN=${DN:-0}
DALL=$(printf '%s\n' "$BANDS" | awk -v p="$DISC" '$3 == p && $4 == 4' | grep -c .)
DALL=${DALL:-0}
COVERNOTE=""
if [ "$DN" -lt "$DALL" ]; then
	COVERNOTE=" ($DN of $DALL $DISC draws carry a histogram; the rest are unmeasured, not constant)"
fi

# ------------------------------------------------ 10. the cat2 control, in-boot
# The control is the cat2 program with the SAME three fields, so it answers
# "what does a program whose field is IGNORED look like in this boot?" without
# reaching across a boot boundary. Its box is read in full: b679's control is
# NOT flat -- 163 of its 4096 dwords have B = 0x00 and R = 0xff in one draw --
# and that per-fragment disagreement is a stronger reference than any single
# dword. Reading only the modal value made this boot look blind when it was
# not.
CTRLNOTE=""
if [ -n "$CTRL" ]; then
	line=$(printf '%s\n' "$JOINED" | awk -v p="$CTRL" '$1 == "OK" && $2 == p { print $3, $4; exit }')
	if [ -z "$line" ]; then
		echo "VERDICT: partial_missing_control -- $CTRL is the same-boot control for $DISC (same three fields, cat2) and it has no attributed histogram, so this boot has nothing to compare the cat1 reading against"
		exit 1
	fi
	set -- $line
	crec=$(hist_lookup "$1" "$2")
	set -- $(box_scan "$crec")
	cu=$1; cmid=$2; cr0=$3; cr255=$4; caz=$5; cas=$6; ctot=$7; cdist=$8
	if [ "$cu" -gt 0 ]; then
		CTRLNOTE="the control $CTRL is a valid reference in this boot: $cu of $ctot dwords in its own draw have B != R, which an honoured field makes impossible"
	elif [ "$cmid" -gt 0 ]; then
		echo "VERDICT: invalid_control_changed -- the cat2 control $CTRL has $cmid of $ctot dwords with B == R OFF both rails, i.e. it now behaves as if its field were honoured, but b678 measured B != R for this program in two boots and b679 does not touch the cat2 path. The instrument moved, so the cat1 reading below is not comparable with b678's"
		exit 1
	elif [ "$cdist" = "1" ] && [ "$caz" -eq "$ctot" ]; then
		echo "VERDICT: invalid_control_blind -- the cat2 control $CTRL returned one dword for its whole box and that dword has every channel 0x00, so the control cannot separate the slots at all in this boot and nothing here is comparable with b678 -- which measured its third slot at 0x40, i.e. a value of about 311"
		exit 1
	else
		echo "VERDICT: invalid_control_rail -- the cat2 control $CTRL varies across its box but every dword is paired at a rail ($cr0 at 0x00, $cr255 at 0xff), so it cannot separate 'one register read twice' from 'two slots that both landed on a rail' and there is nothing in this boot to compare the cat1 reading against"
		exit 1
	fi
fi

# ------------------------------------------------------- 11. the discriminator
line=$(printf '%s\n' "$JOINED" | awk -v p="$DISC" '$1 == "OK" && $2 == p { print $3, $4; exit }')
if [ -z "$line" ]; then
	echo "VERDICT: partial_missing_program -- $DISC is the discriminator and it has no attributed histogram at its own sequence and target, so the question this boot exists to answer was not measured"
	exit 1
fi
set -- $line
DREC=$(hist_lookup "$1" "$2")
set -- $(box_scan "$DREC")
u=$1; dmid=$2; dr0=$3; dr255=$4; daz=$5; das=$6; dtot=$7; ddist=$8

if [ "$DCAT" = "1" ]; then
	P="pass_cat1_regid_honoured"; N="negative_cat1_regid_ignored"
	DG="invalid_cat1_degenerate";  SA="invalid_cat1_saturated_all"
	SP="invalid_cat1_saturated_pair"; ZR="invalid_cat1_zero_rail"
	BR="invalid_cat1_rail"
	WHAT="cat1 mov"
else
	P="pass_regid_honoured"; N="negative_regid_ignored"
	DG="invalid_degenerate";  SA="invalid_saturated"
	SP="invalid_saturated";   ZR="invalid_degenerate"
	BR="invalid_rail"
	WHAT="cat2 mul"
fi

if [ "$dtot" -eq 0 ]; then
	echo "VERDICT: partial_missing_program -- $DISC's joined histogram parsed to zero dwords, so its box is not a measurement"
	exit 1
fi
if [ "$daz" -eq "$dtot" ]; then
	echo "VERDICT: $DG -- every dword in $DISC's box is 0x??000000, i.e. all three probed registers read ZERO in all $dtot fragments, so B == R proves nothing (every register is equal) and the source-field question is not answered"
	exit 1
fi
if [ "$das" -eq "$dtot" ]; then
	echo "VERDICT: $SA -- every dword in $DISC's box is 0x??ffffff, i.e. all three channels saturated in all $dtot fragments, so distinct values may have collapsed into one byte and B == R cannot distinguish 'same register' from 'all clipped'"
	exit 1
fi

# A SINGLE UNPAIRED DWORD IS ENOUGH FOR THE NEGATIVE, and that asymmetry is the
# whole point: an honoured field forces B == R in EVERY fragment, so one
# fragment where they differ rules it out. 4095 agreeing fragments cannot undo
# it. This is the same-draw reference the b678 lesson asks for, taken at
# fragment granularity instead of one dword per draw.
if [ "$u" -gt 0 ]; then
	if [ "$DCAT" = "1" ]; then
		echo "VERDICT: $N -- $DISC returned $u of $dtot dwords in which B and R DIFFER, but both name r1 through cat1, so cat1's source field is IGNORED as well. The fault is therefore NOT in the encoding: two different source fields in two different instruction categories both read by slot, which points at how the program is installed or at what feeds the fragment stage, and no operand change can reach it$COVERNOTE"
	else
		echo "VERDICT: $N -- $DISC returned $u of $dtot dwords in which B and R DIFFER, but both read r1, so the SRC1 regid is IGNORED and the fragment stage reads registers by SLOT. Every scan reading in this project describes a register it does not name, and the 'not in any probed GPR' conclusion must be withdrawn$COVERNOTE"
	fi
	exit 0
fi

# Every dword pairs B == R. That is the direction that needs the value to be
# off the rails, because at a rail two different slots agreeing is
# indistinguishable from one register read twice.
if [ "$dmid" -gt 0 ]; then
	echo "VERDICT: $P -- $DISC ($WHAT) returned $dmid of $dtot dwords with B == R at a value that is on NEITHER rail (0x00/0xff), and no dword anywhere in the box breaks the equality, so the source field SELECTS the register on this path. An honoured field forces B == R in every fragment and the field's value is readable, which is what b678 could not say$COVERNOTE"
	exit 0
fi
if [ "$dr255" -gt 0 ] && [ "$dr0" -eq 0 ]; then
	echo "VERDICT: $SP -- every dword in $DISC's box pairs B == R at 0xff ($dr255 of $dtot), so under 'honoured' r1 >= 1.0 in every fragment and under 'ignored' slots 1 and 3 both clip to 0xff in every fragment. The two are the same observation and the equality cannot separate them, so this boot refuses rather than reporting the answer it was looking for. A bit copy saturates above 1.0; the next instrument needs a SCALE between 1/1242 and 1$COVERNOTE"
	exit 1
fi
if [ "$dr0" -gt 0 ] && [ "$dr255" -eq 0 ]; then
	echo "VERDICT: $ZR -- every dword in $DISC's box pairs B == R at 0x00 ($dr0 of $dtot), so under 'honoured' r1 < 0.002 in every fragment and under 'ignored' slots 1 and 3 are both below 0.002 in every fragment. The two are the same observation and the equality cannot separate them, so this boot refuses rather than reporting the answer it was looking for. A bit copy floors below ~0.002; the next instrument needs a register whose value is off both rails, which no amount of scaling can give a register that holds zero$COVERNOTE"
	exit 1
fi
echo "VERDICT: $BR -- $DISC's box is paired everywhere but splits across BOTH rails ($dr0 at 0x00 and $dr255 at 0xff), so some fragments could have come from one register read twice and others from two slots that both landed on a rail, and nothing in this box separates them$COVERNOTE"
exit 1
