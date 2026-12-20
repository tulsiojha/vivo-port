#!/bin/bash
# b692 verdict -- WAS THE PAGE ITSELF STALE WHEN THE FS READ THE WRONG BLOCK?
#
#   tools/b692-verdict.sh [TAG]        (default b692, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS.
#
# WHY THIS IS A SEPARATE SCRIPT AND NOT A FLAG ON b691's. b691 (docs/11
# 7.254) measured the echo: strips 0 and 1 echoed their own constant blocks
# (0xff80ec3e, 0xff803b7b) but strips 2 and 3 -- draws 3 and 4 of a pass --
# echoed 0xff803b7b, strip 1's block, in both passes. So the FS read UV[1]'s
# block for the last two draws of a pass. Two worlds predict that:
#
#   STALE WRITE    the CPU page itself held UV[1] at the moment the surface
#                  was submitted (the write did not land: the strip index the
#                  write read, the write itself, or the flush)
#   STALE DELIVERY the page held the strip's own UV (the write landed and
#                  was flushed) and the FS still read the older block (the
#                  CP's indirect load, the HLSQ capture, the SP's copy)
#
# b692 separates them with ONE added line: the CPU page at the offset the FS
# const load names (gOP2ConstVirt + gOP2C3FsConstOff, the first four dwords
# = c0.{x,y,z,w}), read in drawSurface() after drawPrepare() and its flush
# and just before the surface submission:
#
#   b692 PAGE band WxH strip K off O cpu 0x........ 0x........ 0x........
#        0x........ want 0x........ 0x........
#
# `cpu` is the page; `want` is the strip's own UV from the table the build
# writes. The echo stream, the strips, the scissor and the UV table are
# b691's, byte for byte: this boot's only variable is the readback print.
#
# ECHO OUTCOMES (the b691 classification, unchanged):
#   all four strips == their own echo, both passes        -> echo_ramp
#   strips 0,1 == own, strips 2,3 == 0xff803b7b (strip 1) -> echo_stale_positional
#   strips 0,1 == own, strip 2 == strip 1's echo and
#     strip 3 == strip 2's echo (one behind)              -> echo_stale_prev
#   every strip == 0xffbf8040 (the static block)          -> echo_kfsconst
#   anything else                                         -> echo_wrong
#
# PAGE x ECHO (the answer this boot asks for; all require the b689/b690
# placement gate: 1024 changed, one distinct dword, bbox in the strip's own
# columns):
#   page == own UV for EVERY strip, echo == own for every strip
#                                                         -> rot_own
#   echo stale (positional or prev) and page == own UV for EVERY strip
#                                                         -> rot_stale
#   echo stale (positional or prev), page own for strips 0,1 and page ==
#     strip 1's UV for strips 2,3                         -> page_stale_echo_stale
#   echo == 0xffbf8040 for every strip                    -> echo_kfsconst
#   anything else                                         -> page_wrong
#
#   rot_stale -- the CPU page held the strip's own UV when the
#   surface was submitted and the FS still read strip 1's block: the block's
#   DELIVERY is stale, not the write. page_stale_echo_stale -- the page
#   itself held strip 1's UV for draws 3 and 4: the WRITE (or the strip the
#   write read) is stale before any GPU work.
#
# THE WITNESS IS THE PRECONDITION. The per-draw b691 ECHO witness must carry
# the two instruction dwords `tools/ir3.py copyconst b692` prints
# (0x00000000 0x20244000 = mov r0.x, c0.x), the program name fo13, a strip in
# 0..3, scx = 16*strip, scw = 16, the strip's own UV words, the c0.z the arm
# tag produces, and a `pred` this script RECOMPUTES from those words. The
# b692 PAGE line must name the same strip and size as its witness, its `off`
# must be 0 or 128, its `want` must be the strip's UV from the table, and
# its `cpu` c0.z must equal the witness's c0z -- a page whose c0.z is not
# the tag would not echo the witness's pred at all. The identity string is
# folded into the witness and the page line (b684's lesson).
#
# THE CONTROL. Each drawSurface() call submits a control draw and then the
# surface draw, both from the same drawPrepare() and the same const page.
# The control echoes the same block; its shape is reported beside the band's
# as CTL=own|strip1|kfsconst|other and changes no branch.
#
set -u

TAG="${1:-b692}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b692"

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
if [ -z "$BUILD" ] && grep -aq 'b692 PAGE band ' "$L"; then
	BUILD="$WANT"
fi
if [ -z "$BUILD" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture carries no build identity line that tools/ir3.py knows and no b692 per-draw page line, so no program table applies to it and its draws cannot be named"
	exit 1
fi
if [ "$BUILD" != "$WANT" ]; then
	echo "VERDICT: invalid_wrong_image -- the capture identifies itself as $BUILD and this script judges $WANT only. $WANT's tokens describe $WANT's question, and a $BUILD capture does not contain that question's measurement"
	exit 1
fi

COPY=$(python3 "$IR3" copyconst "$BUILD" 2>/dev/null)
if [ -z "$COPY" ]; then
	echo "VERDICT: invalid_no_encoding -- tools/ir3.py has no copyconst words for $BUILD, so the witness line cannot be checked against the image's own constants"
	exit 2
fi
WOP1=$(printf '%s\n' "$COPY" | awk '{print $1}')
WOP2=$(printf '%s\n' "$COPY" | awk '{print $2}')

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

# ------------------------------------- 4. the echo witness, the precondition
#
#   OP2 GPU8916 F4b-2b: b691 ECHO band WxH prog <name> op 0x........
#       0x........ strip K scx X scw W uv 0x........ 0x........
#       c0z 0x........ pred 0x........
#
# One per band draw, in draw order, printed before the draw and before its
# b587 M3 line.
WRAW=$(grep -a 'b691 ECHO band ' "$L")
NWIT=$(printf '%s\n' "$WRAW" | grep -c . )
NWIT=${NWIT:-0}
if [ "$NWIT" -eq 0 ]; then
	echo "VERDICT: invalid_no_echo_witness -- the capture carries the b691 identity but no 'b691 ECHO band ...' witness line, so nothing says the band's stream ran fo13 (kIr3CopyConst) or what block it expected; a box from this boot would be some other program's output under a b691 name"
	exit 1
fi
#  band fields: WxH name op1 op2 strip scx scw uvU uvV c0z pred
WIT=$(printf '%s\n' "$WRAW" | sed -n 's/.*\(b691 ECHO band .* pred 0x[0-9a-f]*\).*/\1/p' |
    awk '{print $4, $6, $8, $9, $11, $13, $15, $17, $18, $20, $22}')
if [ -z "$WIT" ] || [ "$(printf '%s\n' "$WIT" | grep -c . )" -ne "$NWIT" ]; then
	echo "VERDICT: invalid_no_echo_witness -- $NWIT witness line(s) exist but $(( $(printf '%s\n' "$WIT" | grep -c . ) )) parse, so the fields the stream carried are not all in the capture"
	exit 1
fi

# The echo the verdict expects from a block: the same arithmetic the driver
# prints, recomputed here from the witness's own words.
calc_echo() {   # $1 = c0z, $2 = v, $3 = u -> 0xff000000|R<<16|G<<8|B
	python3 - "$1" "$2" "$3" <<'PY'
import struct, sys
def u8(h):
    b = int(h, 16) & 0xffffffff
    f = struct.unpack("<f", struct.pack("<I", b))[0]
    if f != f or f <= 0.0:
        return 0
    if f >= 1.0:
        return 255
    return int(f * 255.0 + 0.5)
z, v, u = sys.argv[1], sys.argv[2], sys.argv[3]
print("0x%08x" % (0xff000000 | (u8(z) << 16) | (u8(v) << 8) | u8(u)))
PY
}

# b693 -- THE ALPHA BYTE OF THE ECHO IS THE BLOCK'S c0.w.
#
# The FS copies c0 whole (r0.x<-c0.x, r0.y<-c0.y, r0.z<-c0.z, r0.w<-c0.w) and
# the surface dword is (A<<24)|(R<<16)|(G<<8)|B with R=c0.z, G=c0.y, B=c0.x,
# A=c0.w. The table pred (wpred) is the echo of the strip's own UV and c0.z
# with alpha 0xff -- what the base block at offset 0 gave, because kFsConst's
# c0.w is 1.0. drawPrepare() writes c0.x/y/z into a slot but NOT c0.w, so a
# slot's alpha byte is round(clamp(c0.w)*255) from the page's own c0.w
# (dword 3 of the PAGE readback, uninitialised page memory). own = the
# table's RGB for this strip with alpha from the page's c0.w: an equality
# between the measured echo and the page readback.
echo_with_w() {  # $1 = table pred (RGB), $2 = c0.w -> pred with alpha from c0.w
	python3 - "$1" "$2" <<'PY'
import struct, sys
pred = int(sys.argv[1], 16) & 0xffffffff
w = int(sys.argv[2], 16) & 0xffffffff
f = struct.unpack("<f", struct.pack("<I", w))[0]
if f != f or f <= 0.0:
    a = 0
elif f >= 1.0:
    a = 255
else:
    a = int(f * 255.0 + 0.5)
print("0x%08x" % ((a << 24) | (pred & 0xffffff)))
PY
}

BADW=""
BADP=""
BADT=""
BADM=""
C0Z=""
E1=""
E2=""
while IFS=' ' read -r wh wname wop1 wop2 wstrip wscx wscw wuvu wuvv wc0z wpred; do
	[ -z "${wh:-}" ] && continue
	if [ "$wop1" != "$WOP1" ] || [ "$wop2" != "$WOP2" ]; then
		BADW="$BADW $wh($wop1 $wop2, want $WOP1 $WOP2)"
	fi
	case "$wname" in
	*_fo13) ;;
	*) BADW="$BADW $wh(prog $wname, want fo13)" ;;
	esac
	# b690's strip table, unchanged: strip -> (scx, uvU, uvV)
	case "$wstrip" in
	0) ex="0";  eu="0x3e77c157"; ev="0x3f6ccfc5" ;;
	1) ex="16"; eu="0x3ef78c93"; ev="0x3e6dae60" ;;
	2) ex="32"; eu="0x39d310e7"; ev="0x3e6dae60" ;;
	3) ex="48"; eu="0x3e77c157"; ev="0x3f2b4dea" ;;
	*) ex=""; eu=""; ev="" ;;
	esac
	if [ -z "$ex" ]; then
		BADT="$BADT $wh(strip $wstrip)"
	else
		if [ "$wscx" != "$ex" ] || [ "$wscw" != "16" ]; then
			BADT="$BADT $wh(strip $wstrip scx $wscx scw $wscw, want $ex/16)"
		fi
		if [ "$wuvu" != "$eu" ] || [ "$wuvv" != "$ev" ]; then
			BADT="$BADT $wh(strip $wstrip uv $wuvu $wuvv, want $eu $ev)"
		fi
	fi
	# the witness's prediction must be the echo of ITS OWN words
	want=$(calc_echo "$wc0z" "$wuvv" "$wuvu")
	if [ "$wpred" != "$want" ]; then
		BADP="$BADP $wh(pred $wpred, echo of its own uv/c0z is $want)"
	fi
	if [ -z "$C0Z" ]; then
		C0Z="$wc0z"
	fi
	if [ "$wstrip" = "1" ] && [ -z "$E1" ]; then
		E1="$wpred"
	fi
	if [ "$wstrip" = "2" ] && [ -z "$E2" ]; then
		E2="$wpred"
	fi
done <<EOF
$WIT
EOF
if [ -n "$BADW" ]; then
	echo "VERDICT: invalid_echo_not_carried -- the witness line reports a program or instruction words that are not the echo the image's table names:$BADW . The words in the page are not kIr3CopyConst, so this boot's box is not a constant-block readback"
	exit 1
fi
if [ -n "$BADT" ]; then
	echo "VERDICT: invalid_strip_table -- the witness line's strip, scissor origin or UV words are not the table this build writes:$BADT . The draw that ran is not the strip it claims to be, so its box cannot be attributed to a column range or a block"
	exit 1
fi
if [ -n "$BADP" ]; then
	echo "VERDICT: invalid_prediction -- the witness's pred is not the echo of the uv/c0z words on the same line:$BADP . A prediction that does not follow from the block it names would compare the box against a number nothing computed"
	exit 1
fi
# E1/E2 are only needed to NAME the stale-block shapes; a capture that stops
# short of strip 2 (partial_strip_incomplete) or loses a band line
# (invalid_pairing) must be refused for THAT reason, not for the missing
# witness.  The requirement is enforced inside the stale-block branch below.
K="0xffbf8040"     # the static kFsConst block (0.25, 0.5, 0.75, 1.0)

# ------------------------------------- 4b. the page readback (b692)
#
#   b692 PAGE band WxH strip K off O cpu 0x.. 0x.. 0x.. 0x.. want 0x.. 0x..
#
# One per band draw, printed in drawSurface() after drawPrepare() and its
# flush and just before the surface submission.
PRAW=$(grep -a 'b692 PAGE band ' "$L")
NPAGE=$(printf '%s\n' "$PRAW" | grep -c . )
NPAGE=${NPAGE:-0}
if [ "$NPAGE" -eq 0 ]; then
	echo "VERDICT: invalid_no_page -- the capture carries the b692 identity but no 'b692 PAGE band ...' readback line, so nothing says what the CPU page held when the surface was submitted and the stale block cannot be attributed to the write or to the delivery"
	exit 1
fi
#  page fields: WxH strip off cpu0 cpu1 cpu2 cpu3 want0 want1
PIT=$(printf '%s\n' "$PRAW" | sed -n 's/.*\(b692 PAGE band .* want 0x[0-9a-f]* 0x[0-9a-f]*\).*/\1/p' |
    awk '{print $4, $6, $8, $10, $11, $12, $13, $15, $16}')
if [ -z "$PIT" ] || [ "$(printf '%s\n' "$PIT" | grep -c . )" -ne "$NPAGE" ]; then
	echo "VERDICT: invalid_no_page -- $NPAGE PAGE line(s) exist but $(printf '%s\n' "$PIT" | grep -c . ) parse, so the page fields are not all in the capture"
	exit 1
fi
BADG=""
while IFS=' ' read -r psize pstrip poff pc0 pc1 pc2 pc3 pw0 pw1; do
	[ -z "${psize:-}" ] && continue
	case "$pstrip" in
	0) eu="0x3e77c157"; ev="0x3f6ccfc5" ;;
	1) eu="0x3ef78c93"; ev="0x3e6dae60" ;;
	2) eu="0x39d310e7"; ev="0x3e6dae60" ;;
	3) eu="0x3e77c157"; ev="0x3f2b4dea" ;;
	*) eu=""; ev="" ;;
	esac
	if [ -z "$eu" ]; then
		BADG="$BADG $psize(strip $pstrip)"
		continue
	fi
	if [ "$pw0" != "$eu" ] || [ "$pw1" != "$ev" ]; then
		BADG="$BADG $psize(strip $pstrip want $pw0 $pw1, table $eu $ev)"
	fi
	# b693: the block's address IS the experiment. Slot k lives at
	# 512 + 128*k (above the texture descriptor table at 256..391);
	# a line naming any other offset is not this boot's stream and
	# cannot be compared with the echo.
	want_off=$((512 + 128 * pstrip))
	if [ "$poff" != "$want_off" ]; then
		BADG="$BADG $psize(strip $pstrip off $poff want $want_off)"
	fi
done <<EOF
$PIT
EOF
if [ -n "$BADG" ]; then
	echo "VERDICT: invalid_page_line -- a b692 PAGE line does not carry the table's UV or a legal offset:$BADG . The readback is not the block the table names, so comparing the page with the echo would compare two different blocks"
	exit 1
fi

# THE PAGE LINE BELONGS TO THE WITNESS BESIDE IT: one each per drawSurface()
# call, same strip and band size, and the page's c0.z must be the witness's
# c0z (a page whose c0.z is not the tag would not echo the witness's pred).
if [ "$NPAGE" -ne "$NWIT" ]; then
	echo "VERDICT: invalid_pairing -- $NWIT echo witness line(s) and $NPAGE page readback line(s): one PAGE line is printed per band drawSurface() call beside its witness, so the two lists pair one-to-one; a different count means a line was lost and no witness can be attributed its page"
	exit 1
fi
MERGED=""
BADM2=""
BADZ=""
while IFS='|' read -r wl pl; do
	[ -z "${wl:-}" ] && continue
	set -- $wl
	wsize="$1"; wstrip="$5"; wc0z="${10}"
	set -- $pl
	psize="$1"; pstrip="$2"; poff="$3"; pc0="$4"; pc1="$5"; pc2="$6"; pc3="$7"; pw0="$8"; pw1="$9"
	if [ "$wsize" != "$psize" ] || [ "$wstrip" != "$pstrip" ]; then
		BADM2="$BADM2 ($wsize strip $wstrip vs page $psize strip $pstrip)"
		continue
	fi
	if [ "$pc2" != "$wc0z" ]; then
		BADZ="$BADZ ($wsize strip $wstrip page c0z $pc2, witness c0z $wc0z)"
		continue
	fi
	MERGED="$MERGED$wl $poff $pc0 $pc1 $pc2 $pc3 $pw0 $pw1
"
done <<EOF
$(paste -d'|' <(printf '%s\n' "$WIT") <(printf '%s\n' "$PIT"))
EOF
if [ -n "$BADZ" ]; then
	echo "VERDICT: invalid_page_line -- the page readback's c0.z is not the c0.z the witness beside it names:$BADZ . The echo reads c0.z into RED, so a page whose c0.z is not the tag would not echo the witness's pred and the readback is not the block this draw submitted"
	exit 1
fi
if [ -n "$BADM2" ]; then
	echo "VERDICT: invalid_pairing -- the i-th witness and the i-th page readback disagree on the strip or the band size:$BADM2 . The two lines are printed for the same drawSurface() call, so a disagreement means the lists are not aligned and no page can be attributed to an echo"
	exit 1
fi
WIT="$MERGED"

# ------------------------------------- 5. the box, the join and the bbox
HIST=$(grep -a ': [a-z]* histogram:' "$L" | sed -n 's/.*: [a-z]* histogram: \([0-9]*\) distinct in \([0-9]*\) changed -- \(.*\) other \([0-9]*\) seq \([0-9]*\) box \([0-9]*\) tgt \(0x[0-9a-f]*\) mark \([0-9]*\)$/\5|\1|\2|\3|\4|\6|\7|\8/p' | sed 's/ x/:/g')
BBOX=$(grep -a 'bbox seq ' "$L" | sed -n 's/.*: [a-z]* bbox seq \([0-9]*\) -- \(.*\)$/\1|\2/p')
NHISTRAW=$(grep -ac ': [a-z]* histogram:' "$L")
NHISTRAW=${NHISTRAW:-0}
if [ "$NHISTRAW" -eq 0 ]; then
	echo "VERDICT: partial_no_histogram -- the capture contains no histogram line at all, so nothing was measured; a missing histogram is not a constant reading"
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
hist_lookup() {  # $1 = seq, $2 = tgt (or "-" = any) -> one record
	if [ "$2" = "-" ]; then
		printf '%s\n' "$HIST" | awk -F'|' -v s="$1" '$1 == s && $6 == 64 { print; exit }'
	else
		printf '%s\n' "$HIST" | awk -F'|' -v s="$1" -v t="$2" '$1 == s && $7 == t && $6 == 64 { print; exit }'
	fi
}

BANDS=$(printf '%s\n' "$BAND" | sed -n 's/.*phys \(0x[0-9a-f]*\) landed \([0-9]*\) changed \([0-9]*\)\/[0-9]* .*band \([0-9]*x[0-9]*\) seq \([0-9]*\)\.\.\([0-9]*\) prog ca_uber_fragment_lp0_cp0_\([a-z0-9]*\).*/\5 \6 \7 \2 \3 \1 \4/p')

# PAIR THE TWO STREAMS BY ORDER, ALIGNED ON THE BAND SIZE (b690's repair:
# the console is not atomic and a line can be lost at either end, so the
# alignment is chosen by the one field both records carry and exactly one
# alignment must agree; neither or both -> invalid_pairing).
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
NUNCLIP=0
NSHIFT=0
NMATCH=0
NBAD=0
NMISSC=0
NCTL=0
CTLOWN=0
CTLE1=0
CTLK=0
NPAlIGN=0
M0=0; M1=0; M2=0; M3=0
B0=0; B1=0; B2=0; B3=0
NK=0
SE1_2=0
SE1_3=0
SE2_3=0
CST0=0; CST1=0; CST2=0; CST3=0
POWN=0; PAGE1=0; POTH=0
PO_0=0; PO_1=0; PO_2=0; PO_3=0
P1_0=0; P1_1=0; P1_2=0; P1_3=0
POTHTXT=""
PAGEOBS=""
OBS=""
COBS=""
DETAIL=""
BADTXT=""
MIXTXT=""
SHORTTXT=""
SHIFTTXT=""
UNCLIPTXT=""
PALIGNTXT=""
CTLMISS=""
STRSET=""
while read -r wh wname wop1 wop2 wstrip wscx wscw wuvu wuvv wc0z wpred poff pc0 pc1 pc2 pc3 pw0 pw1 s0 s1 prog landed changed phys bwsize; do
	[ -z "${wh:-}" ] && continue
	[ "$landed" = "4" ] || continue
	if [ "$wh" != "$bwsize" ]; then
		NPAlIGN=$((NPAlIGN + 1))
		PALIGNTXT="$PALIGNTXT $wh(witness) vs $bwsize(band seq $s0..$s1)"
		continue
	fi
	NSCAN=$((NSCAN + 1))
	STRSET="$STRSET $wstrip"
	case "$wstrip" in
	0) CST0=$((CST0 + 1)) ;;
	1) CST1=$((CST1 + 1)) ;;
	2) CST2=$((CST2 + 1)) ;;
	3) CST3=$((CST3 + 1)) ;;
	esac
	want=$((s1 - 1))
	rec=$(hist_lookup "$want" "$phys")
	if [ -z "$rec" ]; then
		NMISS=$((NMISS + 1))
		continue
	fi
	seen=$(printf '%s\n' "$rec" | cut -d'|' -f3)
	if [ "$seen" = "4096" ]; then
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
	set -- $(bbox_of "$want" | head -1)
	bc0="${5:-x}"; bc1="${6:-x}"; br0="${3:-x}"; br1="${4:-x}"
	wantc0=$((wstrip * 16))
	wantc1=$((wantc0 + 15))
	if [ "$bc0" != "$wantc0" ] || [ "$bc1" != "$wantc1" ] ||
	   [ "$br0" != "0" ] || [ "$br1" != "63" ]; then
		NSHIFT=$((NSHIFT + 1))
		SHIFTTXT="$SHIFTTXT $wh(strip $wstrip value $dw bbox r$br0-$br1/c$bc0-$bc1, want r0-63/c$wantc0-$wantc1)"
		continue
	fi
	OBS="$OBS s$wstrip=$dw"
	wown=$(echo_with_w "$wpred" "$pc3")
	if [ "$dw" = "$wown" ]; then
		NMATCH=$((NMATCH + 1))
		case "$wstrip" in
		0) M0=$((M0 + 1)) ;;
		1) M1=$((M1 + 1)) ;;
		2) M2=$((M2 + 1)) ;;
		3) M3=$((M3 + 1)) ;;
		esac
		DETAIL="$DETAIL s$wstrip($dw c$wantc0-$wantc1)"
	else
		NBAD=$((NBAD + 1))
		case "$wstrip" in
		0) B0=$((B0 + 1)) ;;
		1) B1=$((B1 + 1)) ;;
		2) B2=$((B2 + 1)) ;;
		3) B3=$((B3 + 1)) ;;
		esac
		note=""
		if [ "$(printf '%s' "$dw" | cut -c3-8)" = "$(printf '%s' "$wown" | cut -c3-8)" ]; then
			note=" -- the low 24 bits are its own block but the alpha byte is not round(clamp(c0.w)*255) from the page's c0.w (want $wown)"
		else
		case "$dw" in
		"$E1") note=" -- that is strip 1's echo" ;;
		"$E2") note=" -- that is strip 2's echo" ;;
		"$K")  note=" -- that is the static kFsConst block" ;;
		0xff80*) note=" -- that is a strip echo, but not this strip's" ;;
		esac
		fi
		BADTXT="$BADTXT $wh(strip $wstrip: predicted $wown, measured $dw$note)"
	fi
	if [ "$dw" = "$K" ]; then
		NK=$((NK + 1))
	fi
	if [ "$wstrip" = "2" ] && [ "$dw" = "$E1" ]; then
		SE1_2=$((SE1_2 + 1))
	fi
	if [ "$wstrip" = "3" ]; then
		if [ "$dw" = "$E1" ]; then
			SE1_3=$((SE1_3 + 1))
		fi
		if [ "$dw" = "$E2" ]; then
			SE2_3=$((SE2_3 + 1))
		fi
	fi
	# THE PAGE THIS DRAW'S SUBMISSION NAMED (b692): the strip's own UV
	# (own), strip 1's UV (the stale-write signature for strips 0/2/3),
	# or something else.
	if [ "$pc0" = "$pw0" ] && [ "$pc1" = "$pw1" ]; then
		POWN=$((POWN + 1))
		case "$wstrip" in
		0) PO_0=$((PO_0 + 1)) ;;
		1) PO_1=$((PO_1 + 1)) ;;
		2) PO_2=$((PO_2 + 1)) ;;
		3) PO_3=$((PO_3 + 1)) ;;
		esac
	elif [ "$pc0" = "0x3ef78c93" ] && [ "$pc1" = "0x3e6dae60" ]; then
		PAGE1=$((PAGE1 + 1))
		case "$wstrip" in
		0) P1_0=$((P1_0 + 1)) ;;
		1) P1_1=$((P1_1 + 1)) ;;
		2) P1_2=$((P1_2 + 1)) ;;
		3) P1_3=$((P1_3 + 1)) ;;
		esac
	else
		POTH=$((POTH + 1))
		POTHTXT="$POTHTXT s$wstrip($pc0 $pc1)"
	fi
	PAGEOBS="$PAGEOBS s$wstrip=$pc0,$pc1"
	# the control draw of the same drawSurface() call: its own seq is s0
	crec=$(hist_lookup "$s0" "-")
	if [ -z "$crec" ]; then
		NMISSC=$((NMISSC + 1))
		CTLMISS="$CTLMISS $wh(seq $s0)"
	else
		cdw=$(box_values "$crec" | head -1 | cut -d: -f1)
		NCTL=$((NCTL + 1))
		COBS="$COBS c$wstrip=$cdw"
		[ "$cdw" = "$wown" ] && CTLOWN=$((CTLOWN + 1))
		[ -n "$E1" ] && [ "$cdw" = "$E1" ] && CTLE1=$((CTLE1 + 1))
		[ "$cdw" = "$K" ] && CTLK=$((CTLK + 1))
	fi
done <<EOF
$PAIRS
EOF

if [ "$NPAlIGN" -gt 0 ]; then
	echo "VERDICT: invalid_pairing -- $NPAlIGN of the paired (witness, band) lines disagree on the band size:$PALIGNTXT . The witness is printed before the draw and the b587 line after it, so the two lists pair one-to-one in order; a disagreement means a line was lost or corrupted and the witness can no longer be attributed to the box it is being compared with"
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
	echo "VERDICT: partial_echo_box -- $NSHORT of $NSCAN strip box(es) did not change exactly the strip's 1024 dwords:$SHORTTXT . A strip of 16 columns over 64 rows is 1024 fragments; anything else is a different scissor than the one this boot wrote"
	exit 1
fi
if [ "$NMIX" -gt 0 ]; then
	echo "VERDICT: partial_echo_mixed -- $NMIX of $NSCAN strip box(es) carry more than one distinct dword:$MIXTXT . The echo writes one constant block per fragment, so a mixed box is a different observation and not an answer to this question"
	exit 1
fi
if [ "$NUNCLIP" -gt 0 ]; then
	echo "VERDICT: echo_unclipped -- $NUNCLIP of $NSCAN strip draw(s) painted the whole 64x64 box (4096 of 4096 changed):$UNCLIPTXT . The screen scissor did not clip the band, so the echo landed over the whole box and the placement this boot asks about did not happen"
	exit 0
fi
if [ "$NSHIFT" -gt 0 ]; then
	echo "VERDICT: echo_bbox_shifted -- $NSHIFT of $NSCAN strip draw(s) changed 1024 dwords but not in the strip's own columns:$SHIFTTXT . The scissor clipped something, but not where its origin and width said"
	exit 1
fi
if [ "$NMISSC" -gt 0 ]; then
	echo "VERDICT: partial_no_control_histogram -- $NMISSC of $NSCAN band draw(s) have no control histogram at their own seq:$CTLMISS . The control draw is the first submission of the same drawSurface() call and its echo is part of what this boot set out to read"
	exit 1
fi

# the control's shape (reported, changes no branch)
CTLSHAPE="other"
if [ "$NCTL" -gt 0 ] && [ "$CTLOWN" -eq "$NCTL" ]; then
	CTLSHAPE="own"
elif [ "$NCTL" -gt 0 ] && [ "$CTLE1" -eq "$NCTL" ]; then
	CTLSHAPE="strip1"
elif [ "$NCTL" -gt 0 ] && [ "$CTLK" -eq "$NCTL" ]; then
	CTLSHAPE="kfsconst"
fi
CTLTXT="CTL=$CTLSHAPE ($CTLOWN/$NCTL own, $CTLE1/$NCTL strip 1's echo $E1, $CTLK/$NCTL static $K; $COBS)"
PAGETXT="PAGE own $POWN/$NSCAN (by strip $PO_0/$PO_1/$PO_2/$PO_3), strip 1's UV $PAGE1/$NSCAN (s2 $P1_2, s3 $P1_3), other $POTH$POTHTXT; page:$PAGEOBS"

if [ "$NBAD" -gt 0 ]; then
	if [ -z "$E1" ] || [ -z "$E2" ]; then
		echo "VERDICT: invalid_strip_table -- $NBAD of $NSCAN strip draw(s) echoed a dword that is not their own block, but the capture carries no witness for strip 1 or strip 2 (strip 1's echo '$E1', strip 2's echo '$E2'), so the stale-block patterns cannot be named and the outcome families cannot be told apart:$BADTXT . Observed:$OBS . $PAGETXT . $CTLTXT"
		exit 1
	fi
	# STATIC BLOCK: every strip echoes the direct-load kFsConst block.
	if [ "$NK" -eq "$NSCAN" ]; then
		echo "VERDICT: echo_kfsconst -- every one of the $NSCAN strip draws echoed $K, the static kFsConst block (0.25, 0.5, 0.75, 1.0), not the page's per-strip block:$BADTXT . The FS read the direct load and not the indirect page load, so the per-strip UV never reached the shader in this boot. $PAGETXT . $CTLTXT"
		exit 0
	fi
	# IS THE ECHO STALE, AND HOW? positional: strips 0/1 own, strips 2/3
	# both echo strip 1's block. prev: strip 2 echoes strip 1's, strip 3
	# echoes strip 2's (a lag of one draw).
	STALE=0
	PAT=""
	if [ "$M0" -gt 0 ] && [ "$M1" -gt 0 ] && [ "$M2" -eq 0 ] && [ "$M3" -eq 0 ] &&
	   [ "$B2" -gt 0 ] && [ "$SE1_2" -eq "$B2" ] && [ "$SE1_3" -eq "$B3" ]; then
		STALE=1; PAT="positional"
	fi
	if [ "$STALE" = 0 ] && [ "$M0" -gt 0 ] && [ "$M1" -gt 0 ] && [ "$M2" -eq 0 ] && [ "$M3" -eq 0 ] &&
	   [ "$B2" -gt 0 ] && [ "$B3" -gt 0 ] && [ "$SE1_2" -eq "$B2" ] && [ "$SE2_3" -eq "$B3" ]; then
		STALE=1; PAT="prev"
	fi
	if [ "$STALE" = 1 ]; then
		# THE PAGE WAS FRESH FOR EVERY STRIP: the write landed and was
		# flushed; the FS read the older block anyway.
		if [ "$POWN" -eq "$NSCAN" ]; then
			echo "VERDICT: rot_stale -- the echo is stale ($PAT: strips 0 and 1 echo their own blocks $M0/$NSCAN, $M1/$NSCAN, strips 2 and 3 read $E1, strip 1's block) but the CPU page held EVERY strip's own UV when its surface was submitted ($POWN/$NSCAN own, off 512+128*strip): the write landed and was flushed and the FS still read the older block. The block's DELIVERY is stale, not the write:$BADTXT . $PAGETXT . $CTLTXT"
			exit 0
		fi
		# THE PAGE ITSELF HELD STRIP 1'S UV FOR STRIPS 2 AND 3: the write
		# (or the strip the write read) is stale before any GPU work.
		if [ "$PO_0" -eq "$CST0" ] && [ "$PO_1" -eq "$CST1" ] &&
		   [ "$P1_2" -eq "$CST2" ] && [ "$P1_3" -eq "$CST3" ] &&
		   [ "$POTH" -eq 0 ]; then
			echo "VERDICT: page_stale_echo_stale -- the page itself held strip 1's UV (0x3ef78c93 0x3e6dae60, the block that echoes $E1) for strips 2 and 3 when their surfaces were submitted, while strips 0 and 1 held their own: the WRITE (or the strip index the write read) is stale before any GPU work, and the FS read what the page held. The echo is $PAT:$BADTXT . $PAGETXT . $CTLTXT"
			exit 0
		fi
		echo "VERDICT: page_wrong -- the echo is stale ($PAT) but the page fits neither family (neither own UV for every strip nor strip 1's UV for exactly strips 2 and 3):$BADTXT . $PAGETXT . $CTLTXT"
		exit 0
	fi
	echo "VERDICT: page_wrong -- $NBAD of $NSCAN strip draw(s) echoed a dword that is not their own block and the echo matches neither the stale nor the kFsConst shape:$BADTXT . Observed:$OBS . $PAGETXT . $CTLTXT"
	exit 0
fi

for k in 0 1 2 3; do
	if ! printf '%s\n' $STRSET | grep -qx "$k"; then
		echo "VERDICT: partial_strip_incomplete -- strip $k was never drawn in this capture (strips seen: $(printf '%s\n' $STRSET | sort -u | tr '\n' ' ')), so the four-strip ramp is not complete"
		exit 1
	fi
done
if [ "$POWN" -eq "$NSCAN" ]; then
	echo "VERDICT: rot_own -- all $NSCAN strip draws are single dwords in exactly 1024 changed fragments, each equal to the echo of its OWN constant block (RGB from its own UV/c0.z, alpha byte = round(clamp(c0.w)*255) from the same block's c0.w), and the CPU page held that block at submission for every draw:$DETAIL . The page was fresh and the FS read it. $PAGETXT . $CTLTXT"
	exit 0
fi
echo "VERDICT: page_wrong -- every strip draw echoed its own block but the page did not hold the strip's own UV for every draw:$DETAIL . $PAGETXT . $CTLTXT"
exit 0
