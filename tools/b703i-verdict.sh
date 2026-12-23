#!/bin/bash
# b703i verdict -- THE VS-ONLY DRAW IN ITS OWN SUBMISSION WITH ONLY THE TWO SP
# REGISTERS THE BAND'S STREAM DOES NOT WRITE RESTORED (docs/11 7.299)
# (docs/11 7.297): b703g's "vso" submission (drawSurface()'s band branch
# calls drawInto(..., "vso", ...) before the band's own drawInto) with the
# 46-dword restore REMOVED.  The "vso" stream is the 13-dword binning-branch
# VS-only state (SP_SP_CTRL_REG <- 0x00180000 BINNING|SLEEPMODE(1);
# SP_FS_LENGTH_REG <- 0; SP_FS_CTRL_REG0/1 <- {0x00000002, 0x00000000};
# SP_FS_OBJ_OFFSET_REG <- 0x00800000), the colour pipe off (GRAS_SC_CONTROL
# <- 0x00000010 RB_TILING_PASS; RB_RENDER_CONTROL <- rbrc | 0x00001000
# DISABLE_COLOR_PIPE), the VS-only CP_DRAW_INDX (4 dw) and the block's own
# CP_WAIT_FOR_IDLE (2 dw) -- 19 dwords of block, then F2 and the stream's
# own tail, 204 dwords in all.  The band's draw is the next submission:
# b703a's stream byte for byte (189 dw), which writes the band's SP/FS/GRAS/
# RB state and the FS declaration itself.  There is NO `b703i RST prog`
# witness in this build (the restore is compiled out); a capture that
# carries one is refused as invalid_rst_present.
#
#   tools/b703i-verdict.sh [TAG]        (default b703i, log out/TAG-cycle.log)
#
# ONE `VERDICT:` LINE PER LOG, ALWAYS, of the form
#
#   VERDICT: <CATEGORY> [<detail>] -- <message>
#
# CATEGORIES:
#   STATE_PERSISTED        the slot read survived the VS-only draw: fo21 read
#                          fo20's output
#   STAGE_TRANSITION_RESET the VS-only draw cleared the slot read
#   INCONCLUSIVE           the probes ran and produced their markers, but the
#                          readings match neither pre-registered hypothesis
#   INVALID_TEST           precondition/encoding/attribution failed
#   PARTIAL_MEASUREMENT    a required diagnostic is missing
#   GPU_FAILURE            no retire (the VS-only submission's own, or the
#                          band's draw), refused draw, no capture, geometry lost
#
# WHY b703i EXISTS.  b703g (docs/11 7.295-7.296) put the 65-dword block in a
# submission of its own and booted GPU_FAILURE [gpu_vso_no_retire]: the "vso"
# submission's F0/F1/F2 landed (F2 follows the restore, so the block's own
# CP_WAIT_FOR_IDLE passed -- the pipe was idle after the VS-only draw) and
# the stream's own tail CP_WAIT_FOR_IDLE parked with NO draw after the
# restore (RBBM 0xe0004003 busy HI,CP_ME,CP_NRT,HLSQ,GPU_NOHC,GPU).  The
# restore's 46 dwords are therefore what left the pipe busy.  b703i removes
# exactly the restore: one variable against b703g.
#
# PREDICTIONS (docs/11 7.297, written before the flash):
#
#   the "vso" submission retires 4/4 and the band's draw retires 4/4:
#   STATE_PERSISTED          fo21 0x69bf8000 (B=0x00, G=0x80, R=0xbf = fo20's
#                            output), fo7 0x60bf8000, fo18 0x50bf8099,
#                            fo20 0x58bf8000 on surface 1
#   STAGE_TRANSITION_RESET   fo21 0x69000000 (reads cleared), fo7 0x60000000,
#                            fo18 0x50000099, fo20 0x58bf8000 on surface 1
#   the "vso" submission retires 4/4 but the band's draw does not:
#                            GPU_FAILURE [gpu_band_refused]
#   the "vso" submission itself does not retire:
#                            GPU_FAILURE [gpu_vso_no_retire]
#   no "vso" submission at all:
#                            INVALID_TEST [invalid_no_vso_sub_witness]
#
# Each majority may carry the b696 single-channel rail minority (one channel
# byte at 0x00/0xff, A unchanged); anything else is INCONCLUSIVE.
#
# PRECONDITIONS: closure before identity; build identity b703i only; at least
# one `b703i VSO sub fences <n>/4` witness (invalid_no_vso_sub_witness) and at
# least one of them 4/4 (gpu_vso_no_retire); at least one control fences 4/4;
# no refused band draw and no band draw with landed < 4 (gpu_band_refused);
# every band draw's b703i VSO band witness must carry the image's own
# constants, swap 0, mrt0 0, same heights; every judged program must have a
# `b703i VSO prog <name> dw 13 spc 0x00180000 len 0 c0 0x00000002 c1
# 0x00000000 off 0x00800000 sc 0x00000010 rc <rbrc|0x1000>` witness within
# the judged run, carrying the words tools/ir3.py vsodecl derives (each
# value read back from the ring after the write); no `b703i RST prog` line
# anywhere (invalid_rst_present -- this build has no restore); the
# register/category decode of every judged program; every minority slot's
# row/col/parity sums equal to its count.

set -u

TAG="${1:-b703i}"
L="out/${TAG}-cycle.log"
IR3="$(dirname "$0")/ir3.py"
WANT="b703i"

verdict() {   # $1 category, $2 detail, $3 message, $4 exit code
	echo "VERDICT: $1 [$2] -- $3"
	exit "${4:-1}"
}

if ! READS=$(python3 "$IR3" reads 2>/dev/null); then
	verdict INVALID_TEST invalid_no_encoding "tools/ir3.py could not be run, so the expected register encodings do not exist and nothing here can be checked" 2
fi
if [ ! -f "$L" ]; then
	verdict INVALID_TEST invalid_no_log "$L does not exist" 2
fi

# --------------------------------------------------- 0. closure, BEFORE identity
SZ=$(wc -c < "$L" 2>/dev/null || echo 0)
SZ=${SZ:-0}
if [ "$SZ" -lt 64 ]; then
	verdict GPU_FAILURE gpu_no_capture "$L is $SZ bytes: nothing was captured, so there is no boot to read and no image to identify" 1
fi
if ! { grep -aq '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null ||
       grep -aq '=== captured ' "$L" ||
       grep -aq '=== captured ' "out/${TAG}-run.log" 2>/dev/null ||
       grep -aq '=== captured ' "out/${TAG}-run.out" 2>/dev/null; }; then
	verdict GPU_FAILURE gpu_no_capture "no '=== captured' in the cycle log, the cycle out or the run log, so the capture was cut short and its last lines are not its last draws" 1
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
if [ -z "$BUILD" ] && grep -aq 'b703i VSO' "$L"; then
	BUILD="$WANT"
fi
if [ -z "$BUILD" ]; then
	verdict INVALID_TEST invalid_wrong_image "the capture carries no build identity line that tools/ir3.py knows and no b703i VSO line, so no program table applies to it and its draws cannot be named" 1
fi
if [ "$BUILD" != "$WANT" ]; then
	verdict INVALID_TEST invalid_wrong_image "the capture identifies itself as $BUILD and this script judges $WANT only. $WANT's tokens describe $WANT's question, and a $BUILD capture does not contain that question's measurement" 1
fi

CYCLE=$(python3 "$IR3" cycle "$BUILD")
JUDGED="fo21 fo7 fo18 fo20"
SUBJ=$(python3 "$IR3" subjects "$BUILD")
IJ=$(python3 "$IR3" ij "$BUILD" 2>/dev/null)
if [ -z "$IJ" ]; then
	verdict INVALID_TEST invalid_no_encoding "tools/ir3.py has no clip/hlsq3 values for $BUILD, so the witness line cannot be checked against the image's own constants" 2
fi
WH1=$(python3 "$IR3" hlsq1 "$BUILD" 2>/dev/null)
if [ -z "$WH1" ]; then
	verdict INVALID_TEST invalid_no_encoding "tools/ir3.py has no hlsq1 value for $BUILD, so the FRAGCOORD destination cannot be checked against the image's own constants" 2
fi
WFP=$(python3 "$IR3" fp "$BUILD" 2>/dev/null)
if [ -z "$WFP" ]; then
	verdict INVALID_TEST invalid_no_encoding "tools/ir3.py has no fp value for $BUILD, so the register footprint cannot be checked against the image's own constants" 2
fi
WFSP=$(printf '%s\n' "$WFP" | awk '{print $1}')
WVFP=$(printf '%s\n' "$WFP" | awk '{print $2}')
WCLIP=$(printf '%s\n' "$IJ" | awk '{print $1}')
WH3=$(printf '%s\n' "$IJ" | awk '{print $2}')
SWAPS=$(python3 "$IR3" swap "$BUILD" 2>/dev/null || true)
IMM18=$(python3 "$IR3" words fo18 2>/dev/null | awk '{print $1}')
WRD18=$(python3 "$IR3" words fo18 2>/dev/null | awk '{print $2}')
if [ -z "$IMM18" ] || [ -z "$WRD18" ]; then
	verdict INVALID_TEST invalid_no_encoding "tools/ir3.py words fo18 produced no dwords, so the constant-B instruction cannot be checked against the image" 2
fi
W20W=$(python3 "$IR3" words fo20 2>/dev/null | awk '{print $1, $2, $3, $4, $5, $6}')
if [ -z "$W20W" ]; then
	verdict INVALID_TEST invalid_no_encoding "tools/ir3.py words fo20 produced no dwords, so the distinct-channel instructions cannot be checked against the image" 2
fi

swap_of() {   # program -> expected COLOR_SWAP (0 unless ir3.py says otherwise)
	printf '%s\n' "$SWAPS" | awk -v p="$1" '$1 == p { print $2; exit }'
}

# ------------------------------------------------------------- 3. the fences
RET=$(grep -a 'control:' "$L" | grep -ac 'fences 4/4')
RET=${RET:-0}
if [ "$RET" -eq 0 ]; then
	verdict GPU_FAILURE gpu_no_retire "0 control draws reported 'fences 4/4', so the CP never walked past a submission and nothing was measured" 1
fi

# --------------------------------------------------------- 4. the band exists
BAND=$(grep -aE 'b587 M3 surface [12] box 64' "$L")
NBAND=$(printf '%s\n' "$BAND" | grep -c . )
NBAND=${NBAND:-0}
if [ "$NBAND" -eq 0 ]; then
	verdict PARTIAL_MEASUREMENT partial_no_band "no 'b587 M3 surface 1|2 box 64' line, so the band draw never ran and no program was measured" 1
fi

# ------------------------- 3b. the VS-only submission's own fences (b703i)
#
# b703i submits the 65-dword block as its own stream: drawInto(..., "vso",
# ...) waits for its own four fences before the band's draw is built, and
# the driver prints `b703i VSO sub fences <n>/4 changed <c>/<t> tail <w><z><f>`
# after it returns.  Its retirement is the precondition for everything that
# follows: no such line means the submission was never built; no line with
# 4/4 means the VS-only draw (or its restore) hung the pipe in a submission
# of its own, before the band's draw was ever submitted.
NSUB=$(grep -ac 'b703i VSO sub fences ' "$L")
NSUB=${NSUB:-0}
if [ "$NSUB" -eq 0 ]; then
	verdict INVALID_TEST invalid_no_vso_sub_witness "the capture carries no 'b703i VSO sub fences <n>/4' line, so the VS-only submission of b703i was never built or submitted and this boot is not the experiment the script judges" 1
fi
NSUB4=$(grep -a 'b703i VSO sub fences ' "$L" | grep -ac 'fences 4/4')
NSUB4=${NSUB4:-0}
if [ "$NSUB4" -eq 0 ]; then
	verdict GPU_FAILURE gpu_vso_no_retire "$NSUB 'b703i VSO sub' witness line(s) exist but none reports fences 4/4: the VS-only submission did not retire in a stream of its own, so the pipe was hung by the VS-only draw or by its restore before the band's draw was submitted and nothing was measured" 1
fi

# THE REFUSED CHECK COMES BEFORE THE REDIRECT CHECK (b703f attempt 1).
# A refused band line is `b587 M3 surface N box 64 REFUSED by drawSurface`
# and carries NO `prog` token: the surface was never submitted.  The
# redirect check counts surface-1 band lines that do not name fo20, so with
# the refused check second a wedged boot whose surface-1 (fo20) attempts
# were refused was reported `invalid_no_redirect` -- a stream fault that did
# not happen -- instead of the pre-registered `gpu_band_refused`.  A refused
# draw is a GPU precondition failure and must dominate: it says the pipe
# hung and nothing can be read as a value.
REFUSED=$(grep -ac 'REFUSED by drawSurface' "$L")
REFUSED=${REFUSED:-0}
if [ "$REFUSED" -gt 0 ]; then
	verdict GPU_FAILURE gpu_band_refused "$REFUSED of $NBAND band attempts were refused by drawSurface, i.e. the control draw did not retire and the surface was never submitted. The pipe was hung, so this boot measured a machine state that is not the one it set out to measure and nothing in it can be read as a value" 1
fi
# b703i: a band draw with landed < 4 is the other face of the same failure.
# The "vso" submission retired (checked above) and the band's draw after it
# did not -- the state the VS-only submission leaves behind wedges the next
# draw across a submission boundary.  Counted on the b587 line's `landed`
# field, which only landed (non-refused) lines carry.
SHORT=$(printf '%s\n' "$BAND" | grep -c 'landed [0-3] ')
SHORT=${SHORT:-0}
if [ "$SHORT" -gt 0 ]; then
	verdict GPU_FAILURE gpu_band_refused "$SHORT of $NBAND band draws reported landed < 4 after the VS-only submission retired: the band's draw did not retire, so the state the VS-only submission leaves behind wedges the next draw across a submission boundary and nothing can be read as a value" 1
fi
# b703a: the redirect is the b702 control, kept unchanged.  Every surface-1
# band line must be fo20 (the producer), and no surface-2 band line may be
# fo20; otherwise the boot did not run the pre-registered stream.  (Only
# landed band lines reach here: a refused one was caught above.)
B1BAD=$(printf '%s\n' "$BAND" | grep 'b587 M3 surface 1 ' | grep -vc 'prog ca_uber_fragment_lp0_cp0_fo20' )
B1BAD=${B1BAD:-0}
B2BAD=$(printf '%s\n' "$BAND" | grep 'b587 M3 surface 2 ' | grep -c 'prog ca_uber_fragment_lp0_cp0_fo20' )
B2BAD=${B2BAD:-0}
NB1=$(printf '%s\n' "$BAND" | grep -c 'b587 M3 surface 1 ')
NB1=${NB1:-0}
if [ "$NB1" -eq 0 ] || [ "$B1BAD" -ne 0 ] || [ "$B2BAD" -ne 0 ]; then
	verdict INVALID_TEST invalid_no_redirect "the b703 stream keeps b702's redirect: fo20 to surface 1 and fo21/fo7/fo18 to surface 2; this capture has $NB1 surface-1 band line(s), $B1BAD of them not fo20, and $B2BAD surface-2 line(s) that are fo20. The control this boot must preserve is not the stream it ran" 1
fi

# ------------------------------------------------- 5. geometry, the closed stage
FULL=$(printf '%s\n' "$BAND" | grep -ac 'landed 4 changed 4096/4096')
FULL=${FULL:-0}
NL4=$(printf '%s\n' "$BAND" | grep -c 'landed 4')
NL4=${NL4:-0}
if [ "$NL4" -eq 0 ] || [ "$FULL" -eq 0 ]; then
	verdict GPU_FAILURE gpu_geometry_regressed "$NBAND band draws reported, $NL4 landed 4 and none retired with a full 4096/4096 box; geometry is the closed stage and a boot that lost it cannot be read" 1
fi
if [ "$FULL" -ne "$NL4" ]; then
	verdict PARTIAL_MEASUREMENT partial_readback_incomplete "$NL4 band draws landed 4 but only $FULL reported a complete 'changed 4096/4096' readback: the framebuffer readback of the rest is incomplete, and a partial box is not a measurement of the whole surface" 1
fi

# ------------------------------------- 6. the b703 witness, the precondition
WLINES=$(grep -a 'b703i VSO band ' "$L")
NW=$(printf '%s\n' "$WLINES" | grep -c .)
NW=${NW:-0}
if [ "$NW" -eq 0 ]; then
	verdict INVALID_TEST invalid_no_isolate_witness "the capture carries the b703i identity but no 'b703i VSO band WxH prog <name> ... swap S mrt0 R' witness line, so nothing says the band's stream carried the probes or which swap the draw wrote; a reading from this boot would be about an unidentified stream" 1
fi

WH_BAD=""
WS_BAD=""
WH_H=""
SEEN=""
WSIGS=""
while IFS= read -r line; do
	[ -z "$line" ] && continue
	rest=${line#*b703i VSO band }
	# shellcheck disable=SC2086
	set -- $rest
	if [ "$#" -lt 21 ]; then
		verdict INVALID_TEST invalid_no_isolate_witness "a 'b703i VSO band' line has only $# fields, not the 21 the witness prints, so the values the stream carried are not in the capture" 1
	fi
	wh="$1"; k1="$2"; prog="$3"; k2="$4"; hlsq1="$5"; k3="$6"; k4="$7"
	k5="$8"; k6="$9"; k7="${10}"; clip="${11}"; k8="${12}"; hlsq3="${13}"
	k9="${14}"; fsfp="${15}"; k10="${16}"; vsfp="${17}"; k11="${18}"
	swap="${19}"; k12="${20}"; mrt0="${21}"
	if [ "$k1" != "prog" ] || [ "$k2" != "hlsq1" ] || [ "$k3" != "XY" ] ||
	   [ "$k4" != "4->r1.x" ] || [ "$k5" != "ZW" ] || [ "$k6" != "2->r0.z" ] ||
	   [ "$k7" != "clip" ] || [ "$k8" != "hlsq3" ] || [ "$k9" != "fsfp" ] ||
	   [ "$k10" != "vsfp" ] || [ "$k11" != "swap" ] || [ "$k12" != "mrt0" ]; then
		verdict INVALID_TEST invalid_no_isolate_witness "a 'b703i VSO band' line is present but its fields do not parse (keywords: $k1 $k2 $k3 $k4 $k5 $k6 $k7 $k8 $k9 $k10 $k11 $k12), so the values the stream carried are not in the capture" 1
	fi
	if [ "$hlsq1 $clip $hlsq3" != "$WH1 $WCLIP $WH3" ]; then
		verdict INVALID_TEST invalid_isolate_not_carried "the witness line reports hlsq1/clip/hlsq3 = $hlsq1 $clip $hlsq3 but the image's own constants are $WH1 $WCLIP $WH3, so the stream did not carry b703's coordinate stream" 1
	fi
	if [ "$fsfp $vsfp" != "$WFSP $WVFP" ]; then
		verdict INVALID_TEST invalid_isolate_not_carried "the witness line reports fsfp/vsfp = $fsfp/$vsfp but this build's footprint is $WFSP/$WVFP, so the SP was not told the program's register count" 1
	fi
	if [ "$mrt0" != "0" ]; then
		verdict INVALID_TEST invalid_isolate_not_carried "the witness line reports SP_FS_MRT[0].REGID = $mrt0, not 0 (r0), so the colour is not being read from the register the programs write" 1
	fi
	short="${prog#ca_uber_fragment_lp0_cp0_}"
	case " $CYCLE " in
	*" $short "*) ;;
	*)
		verdict INVALID_TEST invalid_isolate_not_carried "the witness names prog $short, which is not in b703's cycle ($CYCLE), so the line describes a draw this build did not select" 1 ;;
	esac
	ws=$(swap_of "$short"); ws=${ws:-0}
	if [ "$swap" != "$ws" ]; then
		verdict INVALID_TEST invalid_swap_not_carried "the witness line for $short reports COLOR_SWAP = $swap but $short's draw must write $ws; the probe's one variable is the swap and it is not the value the stream carried" 1
	fi
	# A program's witness is printed once per pass, so an identical repeat is
	# expected; a CONFLICTING repeat is two different streams wearing one
	# name, and the reading cannot say which one ran.
	sig="$hlsq1|$clip|$hlsq3|$fsfp|$vsfp|$swap|$mrt0|$wh"
	prev=$(printf '%s\n' "$WSIGS" | awk -v p="$short" '$1 == p { print $2; exit }')
	if [ -n "$prev" ] && [ "$prev" != "$sig" ]; then
		verdict INVALID_TEST invalid_duplicate_witness "the witness for $short is carried twice with different values ('$prev' and '$sig'): the same program's stream is described two ways in one capture, so no draw can be attributed to one of them" 1
	fi
	if [ -z "$prev" ]; then
		WSIGS="$WSIGS$short $sig
"
	fi
	h="${wh#*x}"
	wq="${wh%x*}"
	case "$short" in
	fo21) H21="$h"; W21="$wq" ;;
	fo7)  H7="$h"; W7="$wq" ;;
	fo18) H18="$h"; W18="$wq" ;;
	fo20) H20="$h"; W20="$wq" ;;
	esac
	case " $SEEN " in *" $short "*) ;; *) SEEN="$SEEN $short" ;; esac
done <<EOF
$WLINES
EOF

for p in $JUDGED; do
	case " $SEEN " in
	*" $p "*) ;;
	*)
		verdict INVALID_TEST invalid_no_isolate_witness "the capture carries no b703 witness line for $p, so that program's draw was never shown to carry the probe's stream" 1 ;;
	esac
done
if [ "${H18:-}" != "${H21:-}" ] || [ "${H20:-}" != "${H7:-}" ]; then
	verdict INVALID_TEST invalid_not_same_height "fo18 ran at height ${H18:-?} against fo21 at ${H21:-?}, fo20 at ${H20:-?} against fo7 at ${H7:-?}: the probes are judged against same-height references (the minority map is a function of the band height) and this boot did not run them at the same height" 1
fi

# ------------------------------------------- 7. the encoding, from the log itself
BADENC=""
BADCAT=""
NENC=0
while read -r name mark rb rg rr; do
	[ -z "$name" ] && continue
	if [ "$name" = "fo20" ]; then
		line=$(grep -a "b703i VSO [0-9][0-9]*x[0-9][0-9]* prog ca_uber_fragment_lp0_cp0_fo20 " "$L" | head -1)
		if [ -z "$line" ]; then
			continue
		fi
		NENC=$((NENC + 1))
		got=$(printf '%s\n' "$line" | sed -n 's/.*B \(0x[0-9a-f]*\)\/\(0x[0-9a-f]*\) G \(0x[0-9a-f]*\)\/\(0x[0-9a-f]*\) R \(0x[0-9a-f]*\)\/\(0x[0-9a-f]*\).*/\1 \2 \3 \4 \5 \6/p')
		if [ "$got" != "$W20W" ]; then
			BADENC="$BADENC $name(expected words $W20W, log '${got:-none}')"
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
	verdict INVALID_TEST invalid_register_encoding "the instruction words in the image do not encode what the table expects:$BADENC . Every expected dword in this project is derived from that mapping, so this boot measures registers it cannot name" 1
fi
if [ -n "$BADCAT" ]; then
	verdict INVALID_TEST invalid_category_encoding "the draw named a program of one instruction category and the words in the page are of another:$BADCAT . The register fields can be right while the category is wrong, so this boot measured a different instruction from the one it names" 1
fi
if [ "$NENC" -eq 0 ]; then
	verdict PARTIAL_MEASUREMENT partial_no_encoding_evidence "the band ran but no 'b674 BAND ... -> B r? G r? R r?', 'b699 CONSTB' or 'b703i VSO WxH prog ... B 0x../0x..' line exists, so the words that ran cannot be tied to the registers they name" 1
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
	verdict PARTIAL_MEASUREMENT partial_no_histogram "the capture contains no 'surface histogram:' line at all, so nothing was measured; a missing histogram is not a constant reading" 1
fi

if [ -z "$HIST" ]; then
	verdict INVALID_TEST invalid_no_bbox "$NHISTRAW histogram line(s) exist but none has the shape this build prints (distinct/changed/other/seq/box/tgt/mark), so either the image predates the split or the line was truncated before its last field" 1
fi
if [ -z "$BBOX" ] ||
   ! printf '%s\n' "$BBOX" | grep -q '/r[0-9]*-[0-9]*/c[0-9]*-[0-9]*'; then
	verdict INVALID_TEST invalid_no_bbox "$NHISTRAW histogram line(s) exist and parse, but no 'bbox seq' message carries a parsable bounding box, so this image predates the bbox measurement and cannot say where any value is. A count is not a shape, and the question this boot exists to answer was not measured" 1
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
# The sequence number every band draw's surface histogram belongs at.  A
# histogram at another sequence number is a misattribution, not a missing
# measurement; a histogram at another DRAW's expected number is that draw's.
EXPECTED_SEQS=" "
while IFS=' ' read -r s0 s1 prog landed changed phys; do
	[ -z "${prog:-}" ] && continue
	EXPECTED_SEQS="$EXPECTED_SEQS$((s1 - 1)) "
done <<EOF
$BANDS
EOF

# ------------------------------------- 5c. one boot, one run
#
# A CAPTURE CAN HOLD TWO BOOTS. The ramoops ring is the PREVIOUS boot's
# console and the live console follows it. Each boot's band draws are one
# sequence-numbered stream: a draw's surface submission begins where the
# previous one ends (seq s0..s1), so a maximal chain of touching intervals
# is one boot's run. The target does not delimit a run here because fo20 is
# redirected to surface 1 (b702's control): one boot's cycle spans two
# targets. Only a run that drew ALL FOUR programs is a measurement of the
# cycle. b703a's own capture holds boot 1's ring (8 draws, two complete
# cycles: fo21/fo7/fo18/fo20) plus boot 2's live sweep arm, which stopped
# after two draws (fo21, fo7) on its own surface and its own sequence
# stream. Counting those two draws as part of boot 1's cycle turned a
# persisted state into `switch_other` -- the two runs are different boots
# and cannot complete each other.
RUNLINES=$(printf '%s\n' "$BANDS" | awk 'NF == 6 { print $1, $2, $3, $4, $5, $6 }' |
	sort -n -k1 | awk '
	{
		if (NR == 1 || $1 != prev1) run++
		prev1 = $2
		print run "|" $1 "|" $2 "|" $3 "|" $4 "|" $5 "|" $6
	}')
RUNINFO=$(printf '%s\n' "$RUNLINES" | awk -F'|' '
	NF { r = $1; prog[r] = prog[r] " " $4; n[r]++ }
	END { for (r in n) print r, n[r], prog[r] }' | sort -n)
NCOMPLETE=0
JUDGE_RUN=""
RUNTXT=""
while read -r r n progs; do
	[ -z "${r:-}" ] && continue
	comp=1
	for p in fo21 fo7 fo18 fo20; do
		case " $progs " in *" $p "*) ;; *) comp=0 ;; esac
	done
	RUNTXT="$RUNTXT run$r($n draw(s): $(printf '%s' "$progs" | sed 's/^ *//; s/ /,/g'))"
	if [ "$comp" = 1 ]; then
		NCOMPLETE=$((NCOMPLETE + 1))
		JUDGE_RUN="$r"
	fi
done <<EOF
$RUNINFO
EOF
if [ "$NCOMPLETE" -eq 0 ]; then
	verdict PARTIAL_MEASUREMENT partial_run_incomplete "no single boot's run drew all four programs, so the cycle is not complete; the band draws group by sequence continuity (one run per boot):$RUNTXT . A program drawn in another boot cannot complete this one's cycle" 1
fi
if [ "$NCOMPLETE" -gt 1 ]; then
	verdict INVALID_TEST invalid_boot_mix "the capture holds $NCOMPLETE complete four-program runs on different boots:$RUNTXT . Each boot starts its own sequence stream, so these are different boots' runs; this script judges one boot's run and cannot say which one a single verdict would be about" 1
fi
RUNOF=$(printf '%s\n' "$RUNLINES" | awk -F'|' 'NF { print ($3 - 1) "|" $1 }')
EXCL=""

JOINED=""
while IFS=' ' read -r s0 s1 prog landed changed phys; do
	[ -z "${prog:-}" ] && continue
	[ "$landed" = "4" ] || continue
	want=$((s1 - 1))
	rec=$(hist_lookup "$want" "$phys")
	rr=$(printf '%s\n' "$RUNOF" | awk -F'|' -v s="$want" '$1 == s { print $2; exit }')
	if [ -n "$rr" ] && [ "$rr" != "$JUDGE_RUN" ]; then
		EXCL="$EXCL $prog@seq$want($phys)"
		continue
	fi
	if [ -z "$rec" ]; then
		# A histogram exists for this target but at a sequence number no
		# band draw's surface belongs at: the measurement is attributed
		# to the wrong draw.
		other=""
		for s in $(printf '%s\n' "$HIST" | awk -F'|' -v t="$phys" '$7 == t && $6 == 64 { print $1 }'); do
			case "$EXPECTED_SEQS" in
			*" $s "*) ;;
			*) other="$other $s" ;;
			esac
		done
		if [ -n "$other" ]; then
			verdict INVALID_TEST invalid_seq_mismatch "the band draw $prog reports surface seq $s0..$s1 (its histogram belongs at seq $want) but the only surface histogram(s) for target $phys sit at seq$other, which no band draw's surface belongs at -- the measurement is attributed to a different sequence number" 1
		fi
		JOINED="$JOINED
MISSING $prog $want $phys"
		continue
	fi
	JOINED="$JOINED
OK $prog $want $phys"
done <<EOF
$BANDS
EOF
EXCLTXT=""
if [ -n "$EXCL" ]; then
	EXCLTXT=" Not judged: $(printf '%s\n' $EXCL | grep -c .) draw(s) from another boot's incomplete run:$EXCL -- excluded because one boot's run is the draws of one sequence stream and only a run with all four programs is a measurement"
fi

# ------------------- 6c. THE VS-ONLY DRAW AND ITS RESTORE (b703i's one variable)
#
# b703i's ONE variable against b703a is a VS-only (no-FS) draw inserted in
# the band's own draw submission immediately before the band's draw:
#   VSO: fd3's binning-branch fragment state (SP_SP_CTRL_REG <- 0x00180000
#        BINNING|SLEEPMODE(1); SP_FS_LENGTH_REG <- 0; SP_FS_CTRL_REG0/1
#        2-dword <- {0x00000002 (THREADMODE MULTI|INSTRBUFFERMODE BUFFER),
#        0x00000000}; SP_FS_OBJ_OFFSET_REG <- 0x00800000) and the colour pipe
#        off (GRAS_SC_CONTROL <- 0x00000010 RENDER_MODE(RB_TILING_PASS);
#        RB_RENDER_CONTROL <- rbrc | 0x00001000 DISABLE_COLOR_PIPE) --
#        13 dwords (2+2+3+2+2+2) -- then CP_DRAW_INDX_OP (4 dwords),
#        CP_WAIT_FOR_IDLE (2 dwords) and
#   RST: the restore -- the bind's and the stream's own words: SP_SP_CTRL_REG
#        <- 0x00100000, SP_FS_LENGTH_REG <- 5, SP_FS_CTRL_REG0/1 2-dword <-
#        {0x05341014, 0x3f001404}, SP_FS_OBJ_OFFSET_REG/START 2-dword <-
#        {0x00800000, gOP2BandFsPhys}, CP_LOAD_STATE FS SHADER + FS CONSTANTS
#        (13 + 19 = 32 dwords), GRAS_SC_CONTROL <- 0, RB_RENDER_CONTROL <-
#        rbrc -- 46 dwords (2+2+3+3+32+2+2).
# The driver prints, per band submission, `b703i VSO prog <name> dw <n>
# spc 0x<..> len <..> c0 0x<..> c1 0x<..> off 0x<..> sc 0x<..> rc 0x<..>` and
# `b703i RST prog <name> dw <n> spc 0x<..> len <..> c0 0x<..> c1 0x<..>
# off 0x<..> fs <..> sc 0x<..> rc 0x<..>`, every value READ BACK from the
# ring after the write.  The static words are checked against tools/ir3.py
# vsodecl; the two rc values are checked against the band's own width W (the
# band witness's `WxH`): rbrc = (((W >> 5) & 0xff) << 4) | 0x0003c000, RST rc
# == rbrc and VSO rc == rbrc | 0x00001000.
#
# ATTRIBUTION: a submission's witnesses are printed while its stream is
# built, before that draw's `b587 M3` line; the awk attaches each pair to the
# band draw that follows it, and draws of another boot's run are excluded
# exactly as the run grouping excludes them.
VDECL=$(python3 "$IR3" vsodecl "$BUILD" 2>/dev/null)
if [ -z "$VDECL" ]; then
	verdict INVALID_TEST invalid_no_encoding "tools/ir3.py vsodecl produced no expected VS-only/restore words for $BUILD, so the VSO/RST witnesses cannot be checked against the image's own field arithmetic" 2
fi
read -r VDWV RDWV VSPC VLEN VC0 VC1 VOFF VSC VSPCR VLENR VC0R VC1R VOFFR VFSD VCOORD VDIS <<EOF
$VDECL
EOF
# b703i: the two-word restore (SP_SP_CTRL <- 0x00100000, SP_FS_LENGTH <- 5):
# two 1-dword type0 writes = 2 + 2 = 4 dwords; the expected spc/len values are
# vsodecl's spc_rst / len_rst (VSPCR / VLENR).
VR2DW=$(( 2 + 2 ))
NV=$(grep -ac 'b703i VSO prog ' "$L")
NV=${NV:-0}
NV2=$(grep -ac 'b703i RST2 prog ' "$L")
NV2=${NV2:-0}
NR=$(grep -ac 'b703i RST prog ' "$L")
NR=${NR:-0}
if [ "$NR" -gt 0 ]; then
	verdict INVALID_TEST invalid_rst_present "the capture carries $NR 'b703i RST prog ...' witness line(s), but this build compiles the restore out and has no RST witness; the capture is not a b703i no-restore boot" 1
fi
if [ "$NV" -eq 0 ]; then
	verdict INVALID_TEST invalid_no_vso_witness "the capture carries the b703i identity but $NV 'b703i VSO prog ...' witness line(s), so nothing says the band's stream carried the VS-only draw; without them this boot is b703a with a renamed string" 1
fi
VDRAW=$(awk -v cyc="$CYCLE" '
	/b703i VSO prog / {
		s = $0
		sub(/.*b703i VSO prog /, "", s)
		n = split(s, f, " ")
		if (n < 17 || f[2] != "dw" || f[4] != "spc" || f[6] != "len" ||
		    f[8] != "c0" || f[10] != "c1" || f[12] != "off" ||
		    f[14] != "sc" || f[16] != "rc") {
			print "BADPARSE|VSO|" s
			next
		}
		p = f[1]
		sub(/^ca_uber_fragment_lp0_cp0_/, "", p)
		if (index(" " cyc " ", " " p " ") == 0) {
			print "BADPROG|VSO|" p
			next
		}
		pendV[p] = f[3] "/" f[5] "/" f[7] "/" f[9] "/" f[11] "/" f[13] "/" f[15] "/" f[17]
		next
	}
	/b703i RST prog / {
		s = $0
		sub(/.*b703i RST prog /, "", s)
		n = split(s, f, " ")
		if (n < 19 || f[2] != "dw" || f[4] != "spc" || f[6] != "len" ||
		    f[8] != "c0" || f[10] != "c1" || f[12] != "off" ||
		    f[14] != "fs" || f[16] != "sc" || f[18] != "rc") {
			print "BADPARSE|RST|" s
			next
		}
		p = f[1]
		sub(/^ca_uber_fragment_lp0_cp0_/, "", p)
		if (index(" " cyc " ", " " p " ") == 0) {
			print "BADPROG|RST|" p
			next
		}
		pendR[p] = f[3] "/" f[5] "/" f[7] "/" f[9] "/" f[11] "/" f[13] "/" f[15] "/" f[17] "/" f[19]
		next
	}
	/b703i RST2 prog / {
		s = $0
		sub(/.*b703i RST2 prog /, "", s)
		n = split(s, f, " ")
		if (n < 7 || f[2] != "dw" || f[4] != "spc" || f[6] != "len") {
			print "BADPARSE|RST2|" s
			next
		}
		p = f[1]
		sub(/^ca_uber_fragment_lp0_cp0_/, "", p)
		if (index(" " cyc " ", " " p " ") == 0) {
			print "BADPROG|RST2|" p
			next
		}
		pendR2[p] = f[3] "/" f[5] "/" f[7]
		next
	}
	/b587 M3 surface [12] box 64 / {
		if (!match($0, /seq [0-9]+\.[0-9]+/) && !match($0, /seq [0-9]+\.\.[0-9]+/)) next
		q = substr($0, RSTART + 4, RLENGTH - 4)
		split(q, ab, /\.\./)
		p = $0
		sub(/.*prog ca_uber_fragment_lp0_cp0_/, "", p)
		sub(/[^a-z0-9].*$/, "", p)
		if (pendV[p] != "" || pendR[p] != "" || pendR2[p] != "") {
			print ab[1] "|" ab[2] "|" p "|" pendV[p] "|" pendR[p] "|" pendR2[p]
			pendV[p] = ""; pendR[p] = ""; pendR2[p] = ""
		}
	}
' "$L")
VBADPARSE=$(printf '%s\n' "$VDRAW" | awk -F'|' '$1 == "BADPARSE" { print $2"/"$3; exit }')
if [ -n "$VBADPARSE" ]; then
	verdict INVALID_TEST invalid_no_vso_witness "a 'b703i VSO prog'/'b703i RST prog' line is present but its fields do not parse ($VBADPARSE), so the state words and their read-back values are not in the capture" 1
fi
VBADPROG=$(printf '%s\n' "$VDRAW" | awk -F'|' '$1 == "BADPROG" { print $2"/"$3; exit }')
if [ -n "$VBADPROG" ]; then
	verdict INVALID_TEST invalid_no_vso_witness "a VSO/RST witness names prog $VBADPROG, which is not in b703i's cycle ($CYCLE), so the line describes a draw this build did not select" 1
fi
VSEEN=""
VSEENR=""
VSEEN2=""
VBAD=""
VBAD2=""
VEXCL=""
NVJ=0
NRJ=0
NR2J=0
while IFS='|' read -r ds0 ds1 dprog dvals dvalsr dvalsr2; do
	[ -z "${dprog:-}" ] && continue
	case "$ds0" in BADPARSE|BADPROG) continue ;; esac
	want=$((ds1 - 1))
	rr=$(printf '%s\n' "$RUNOF" | awk -F'|' -v s="$want" '$1 == s { print $2; exit }')
	if [ -n "$rr" ] && [ "$rr" != "$JUDGE_RUN" ]; then
		VEXCL="$VEXCL $dprog@seq$want"
		continue
	fi
	case "$dprog" in
	fo21) wband="${W21:-}" ;;
	fo7)  wband="${W7:-}" ;;
	fo18) wband="${W18:-}" ;;
	fo20) wband="${W20:-}" ;;
	*)    wband="" ;;
	esac
	if [ -z "$wband" ]; then
		VBAD="$VBAD $dprog(no-band-width)"
		continue
	fi
	expRbrc=$(( (((wband >> 5) & 255) << 4) | VCOORD ))
	expRbrcH=$(printf '0x%08x' "$expRbrc")
	expVsoRcH=$(printf '0x%08x' $(( expRbrc | VDIS )))
	if [ -n "$dvals" ]; then
		NVJ=$((NVJ + 1))
		set -- $(printf '%s' "$dvals" | tr '/' ' ')
		if [ "$#" -ne 8 ]; then
			VBAD="$VBAD $dprog(vso-bad-entry)"
		elif [ "$1" != "$VDWV" ] || [ "$2" != "$VSPC" ] || [ "$3" != "$VLEN" ] ||
		   [ "$4" != "$VC0" ] || [ "$5" != "$VC1" ] || [ "$6" != "$VOFF" ] ||
		   [ "$7" != "$VSC" ] || [ "$8" != "$expVsoRcH" ]; then
			VBAD="$VBAD $dprog(vso dw $1 spc $2 len $3 c0 $4 c1 $5 off $6 sc $7 rc $8, want dw $VDWV spc $VSPC len $VLEN c0 $VC0 c1 $VC1 off $VOFF sc $VSC rc $expVsoRcH)"
		fi
		case " $VSEEN " in *" $dprog "*) ;; *) VSEEN="$VSEEN $dprog" ;; esac
	fi
	if [ -n "$dvalsr" ]; then
		NRJ=$((NRJ + 1))
		set -- $(printf '%s' "$dvalsr" | tr '/' ' ')
		if [ "$#" -ne 9 ]; then
			VBAD="$VBAD $dprog(rst-bad-entry)"
		elif [ "$1" != "$RDWV" ] || [ "$2" != "$VSPCR" ] || [ "$3" != "$VLENR" ] ||
		   [ "$4" != "$VC0R" ] || [ "$5" != "$VC1R" ] || [ "$6" != "$VOFFR" ] ||
		   [ "$7" != "$VFSD" ] || [ "$8" != "0x00000000" ] || [ "$9" != "$expRbrcH" ]; then
			VBAD="$VBAD $dprog(rst dw $1 spc $2 len $3 c0 $4 c1 $5 off $6 fs $7 sc $8 rc $9, want dw $RDWV spc $VSPCR len $VLENR c0 $VC0R c1 $VC1R off $VOFFR fs $VFSD sc 0x00000000 rc $expRbrcH)"
		fi
		case " $VSEENR " in *" $dprog "*) ;; *) VSEENR="$VSEENR $dprog" ;; esac
	fi
	if [ -n "${dvalsr2:-}" ]; then
		NR2J=$((NR2J + 1))
		set -- $(printf '%s' "$dvalsr2" | tr '/' ' ')
		if [ "$#" -ne 3 ]; then
			VBAD2="$VBAD2 $dprog(rst2-bad-entry)"
		elif [ "$1" != "$VR2DW" ] || [ "$2" != "$VSPCR" ] || [ "$3" != "$VLENR" ]; then
			VBAD2="$VBAD2 $dprog(rst2 dw $1 spc $2 len $3, want dw $VR2DW spc $VSPCR len $VLENR)"
		fi
		case " $VSEEN2 " in *" $dprog "*) ;; *) VSEEN2="$VSEEN2 $dprog" ;; esac
	fi
done <<EOF
$VDRAW
EOF
VEXCLTXT=""
if [ -n "$VEXCL" ]; then
	VEXCLTXT=" Not judged: $(printf '%s\n' $VEXCL | grep -c .) draw(s) from another boot's run:$VEXCL -- excluded like the run grouping excludes them"
fi
if [ "$NVJ" -eq 0 ]; then
	verdict INVALID_TEST invalid_no_vso_witness "$NV VSO witness line(s) exist in the capture but $NVJ belong to the judged run's band draws, so the VS-only draw was not shown on the stream that is being judged$VEXCLTXT" 1
fi
if [ -n "$VBAD" ]; then
	verdict INVALID_TEST invalid_vso_reg "the VSO witness does not report the pre-registered words (VSO: dw $VDWV spc $VSPC len $VLEN c0 $VC0 c1 $VC1 off $VOFF sc $VSC rc <rbrc|0x1000>; rbrc = (((W >> 5) & 0xff) << 4) | $VCOORD):$VBAD -- the VS-only draw is fd3's binning-branch FS state (SP_FS_LENGTH 0, FS_CTRL_REG0 0x2, FS_CTRL_REG1 0, OBJ_OFFSET 128<<16, SP_SP_CTRL BINNING) with the colour pipe off (GRAS_SC_CONTROL RB_TILING_PASS, RB_RENDER_CONTROL DISABLE_COLOR_PIPE), and this build emits no restore$VEXCLTXT" 1
fi
for p in $JUDGED; do
	case " $VSEEN " in
	*" $p "*) ;; *) verdict INVALID_TEST invalid_no_vso_witness "the capture carries no 'b703i VSO prog' witness for $p within the judged run, so that program's draw was never shown to carry the VS-only draw$VEXCLTXT" 1 ;;
	esac
done
# b703i: the two-word restore witness.  A capture without it never carried the
# SP_SP_CTRL/SP_FS_LENGTH writes, so the band's draw was not issued with its
# own SP state and the boot is not this experiment.
if [ "$NV2" -eq 0 ]; then
	verdict INVALID_TEST invalid_rst2_missing "the capture carries no 'b703i RST2 prog <name> dw 4 spc 0x00100000 len 5' witness line, so nothing says the two SP registers the band's stream does not write were restored in the \"vso\" stream" 1
fi
if [ "$NR2J" -eq 0 ]; then
	verdict INVALID_TEST invalid_rst2_missing "$NV2 'b703i RST2 prog' witness line(s) exist in the capture but none belongs to the judged run's band draws, so the two-word restore was not shown on the stream that is being judged$VEXCLTXT" 1
fi
if [ -n "$VBAD2" ]; then
	verdict INVALID_TEST invalid_rst2_reg "the RST2 witness does not report the pre-registered words (dw $VR2DW spc $VSPCR len $VLENR):$VBAD2 -- the two SP registers the band's stream does not write were not restored to the band's own state" 1
fi
for p in $JUDGED; do
	case " $VSEEN2 " in
	*" $p "*) ;; *) verdict INVALID_TEST invalid_rst2_missing "the capture carries no 'b703i RST2 prog' witness for $p within the judged run, so that program's band draw was not shown to follow the two-word restore$VEXCLTXT" 1 ;;
	esac
done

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
	verdict INVALID_TEST invalid_misattributed "surface histogram(s)$ORPH carry a diagnostic program's marker yet belong to no band draw's surface submission, so a measured dword that looks like a subject cannot be attributed to the draw that produced it" 1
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
	verdict INVALID_TEST invalid_duplicate_marker "two different programs produced the same marker byte:$DUP . Attribution is by marker, so a shared marker makes both readings unattributable" 1
fi
if [ -n "$BADVAL" ]; then
	verdict INVALID_TEST invalid_wrong_value "a joined box carries a different program's marker:$BADVAL . The page did not hold the program the draw named, so this boot describes another program" 1
fi

# ------------------------------------------------------------- 10. coverage
COV=""
for name in $JUDGED; do
	if ! printf '%s\n' "$JOINED" | awk -v p="$name" '$1 == "OK" && $2 == p { f = 1 } END { exit !f }'; then
		COV="$COV $name"
	fi
done
if [ -n "$COV" ]; then
	verdict PARTIAL_MEASUREMENT partial_missing_program "no attributed histogram for:$COV . The program ran but its measurement is missing, and a missing measurement is not a constant one" 1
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
			verdict INVALID_TEST invalid_no_rowhist "$prog seq $seq slot $dw carries a histogram count of $cnt but the per-row/col/parity lines are missing (rows='${rh:+yes}', cols='${ch:+yes}', par='${ph:+yes}'). The row map is the measurement this boot exists to take; a missing map is not a scatter" 1
		fi
		rs=$(sumhex "$rh"); cs=$(sumhex "$ch")
		if [ "$rs" = "BAD" ] || [ "$cs" = "BAD" ]; then
			verdict INVALID_TEST invalid_rowhist_mismatch "$prog seq $seq slot $dw has a rows/cols string that is not 128 hex characters (truncated by the console or not printed whole), so the map cannot be summed" 1
		fi
		set -- $rs; rsum=$1
		set -- $cs; csum=$1
		ps=$(printf '%s' "$ph" | awk -F'|' '{ print $1 + $2 + $3 + $4 }')
		if [ "$rsum" -ne "$cnt" ] || [ "$csum" -ne "$cnt" ] || [ "$ps" -ne "$cnt" ]; then
			verdict INVALID_TEST invalid_rowhist_mismatch "$prog seq $seq slot $dw: histogram count $cnt but rows sum $rsum, cols sum $csum, par sum $ps -- the map and the count disagree, so neither can be trusted" 1
		fi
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
	verdict INVALID_TEST invalid_no_rowhist "none of the joined boxes carries a non-modal slot, so no minority exists to place; the references alone should carry one and a boot with none has lost the b696 state" 1
fi

mapset() {   # $1 = prog, $2 = optional majority dword -> sorted rail|rows|cols|par
	printf '%s\n' "$MAPS" | awk -F'|' -v p="$1" -v m="${2:-}" \
	    '$1 == p && (m == "" || $3 == m) { print $4"|"$5"|"$6"|"$7 }' | sort -u
}

# ------------------------------------------------------- 12. the classification
#
# b696-b702: the reference majority is the previous draw's channels and its
# minority is a single-channel rail on the B byte (0x00/0xff), A unchanged.
rail_kind() {   # $1 = modal dword, $2 = slots -> flat|ok|bad:<slots>
	local dwM="$1" slots="$2" m0 m1 m2 m3 nn=0 bad=""
	m0=$((dwM & 255)); m1=$(((dwM >> 8) & 255))
	m2=$(((dwM >> 16) & 255)); m3=$(((dwM >> 24) & 255))
	while IFS=: read -r dw cnt; do
		[ -z "$dw" ] && continue
		[ "$dw" = "$dwM" ] && continue
		nn=$((nn + 1))
		b0=$((dw & 255)); b1=$(((dw >> 8) & 255))
		b2=$(((dw >> 16) & 255)); b3=$(((dw >> 24) & 255))
		nchg=0; okch=1
		if [ "$b0" -ne "$m0" ]; then
			nchg=$((nchg + 1))
			{ [ "$b0" -eq 0 ] || [ "$b0" -eq 255 ]; } || okch=0
		fi
		if [ "$b1" -ne "$m1" ]; then
			nchg=$((nchg + 1))
			{ [ "$b1" -eq 0 ] || [ "$b1" -eq 255 ]; } || okch=0
		fi
		if [ "$b2" -ne "$m2" ]; then
			nchg=$((nchg + 1))
			{ [ "$b2" -eq 0 ] || [ "$b2" -eq 255 ]; } || okch=0
		fi
		if [ "$b3" -eq "$m3" ] && [ "$nchg" -eq 1 ] && [ "$okch" -eq 1 ]; then
			:
		else
			bad="$bad $dw"
		fi
	done <<EOF
$slots
EOF
	if [ -n "$bad" ]; then echo "bad:$bad"; return; fi
	if [ "$nn" -eq 0 ]; then echo flat; return; fi
	echo ok
}

# The pre-registered states.  Each judged program gets a state label:
#   persist  -- the value the state gives if it survived the extra declaration
#   reset    -- the value the state gives if the declaration cleared the reads
#   other    -- neither: INCONCLUSIVE
ST21=""; MAJ21=""; CLS21=""
ST7="";  MAJ7="";  CLS7=""
ST18=""; MAJ18=""; CLS18=""
ST20=""; MAJ20=""; CLS20=""
BADSTATE=""
while IFS=' ' read -r tag prog seq phys; do
	[ "$tag" = "OK" ] || continue
	rec=$(hist_lookup "$seq" "$phys")
	[ -z "$rec" ] && continue
	slots=$(box_values "$rec")
	modal=$(printf '%s\n' "$slots" | sort -t: -k2 -nr | head -1)
	dwM=${modal%%:*}
	[ -z "$dwM" ] && continue
	k=$(rail_kind "$dwM" "$slots")
	case "$k" in
	ok) c="rail" ;;
	flat) c="flat" ;;
	*) c="unexpected" ;;
	esac
	case "$prog" in
	fo21)
		case "$dwM" in
		0x69bf8000) ST21="persist" ;;
		0x69000000) ST21="reset" ;;
		*) ST21="other" ;;
		esac
		MAJ21="$dwM"; CLS21="$c"
		;;
	fo7)
		case "$dwM" in
		0x60bf8000) ST7="persist" ;;
		0x60000000) ST7="reset" ;;
		*) ST7="other" ;;
		esac
		MAJ7="$dwM"; CLS7="$c"
		;;
	fo18)
		# marker 0x50, B the immediate 0x99; G/R are the reference reads.
		case "$dwM" in
		0x50bf8099) ST18="persist" ;;
		0x50000099) ST18="reset" ;;
		*) ST18="other" ;;
		esac
		MAJ18="$dwM"; CLS18="$c"
		;;
	fo20)
		case "$dwM" in
		0x58bf8000) ST20="persist" ;;
		*) ST20="other" ;;
		esac
		MAJ20="$dwM"; CLS20="$c"
		;;
	esac
	if [ "$c" = "unexpected" ]; then
		BADSTATE="$BADSTATE $prog/$seq majority $dwM (class $k)"
	fi
done <<EOF
$JOINED
EOF

# ------------------------------------------------------- 13. the map equality
MAP=""
CMP18="na"
CMP20="na"
if [ "$CLS18" = "rail" ]; then
	if [ "$(mapset fo18)" = "$(mapset fo21 "$MAJ21")" ]; then
		CMP18="same"
	else
		CMP18="differs"
	fi
fi
if [ "$CLS20" = "rail" ]; then
	if [ "$(mapset fo20)" = "$(mapset fo7 "$MAJ7")" ]; then
		CMP20="same"
	else
		CMP20="differs"
	fi
fi
if [ "$CMP18" = "differs" ] || [ "$CMP20" = "differs" ]; then
	MAP="differs"
elif [ "$CMP18" = "na" ] && [ "$CMP20" = "na" ]; then
	MAP="na"
else
	MAP="same"
fi

echo "READINGS: fo21 $MAJ21 ($ST21/$CLS21), fo7 $MAJ7 ($ST7/$CLS7), fo18 $MAJ18 ($ST18/$CLS18), fo20 $MAJ20 ($ST20/$CLS20)"
echo "MAP: fo18/fo21 $CMP18, fo20/fo7 $CMP20 -> $MAP"

if [ -n "$BADSTATE" ]; then
	verdict INCONCLUSIVE vso_unexpected "a probe's box is neither flat nor a single-channel rail minority on its pre-registered majority:$BADSTATE . The box is not in a state the prediction names, so the question cannot be answered from it$EXCLTXT" 1
fi

if [ "$ST21" = "persist" ] && [ "$ST7" = "persist" ] && [ "$ST18" = "persist" ] && [ "$ST20" = "persist" ]; then
	verdict STATE_PERSISTED "vso_persist_map_${MAP}" "the slot read survived the VS-only draw: fo21 read fo20's output 0x58bf8000 (B 0x00, G 0x80, R 0xbf) as 0x69bf8000, fo7 read fo21's output as 0x60bf8000, fo18 0x50bf8099, fo20 0x58bf8000 on surface 1. The previous draw's output follows the pipe across a VS-only (no-FS) draw in a submission of its own before the band's draw -- fd3's binning-branch FS state (SP_FS_LENGTH 0, FS_CTRL_REG0 0x2, FS_CTRL_REG1 0, OBJ_OFFSET 128<<16, SP_SP_CTRL BINNING) with the colour pipe off (GRAS_SC_CONTROL RB_TILING_PASS, RB_RENDER_CONTROL DISABLE_COLOR_PIPE), the band's vertices and no fragment program, CP_WAIT_FOR_IDLE, then the restore of the band's own state; fo21's box is $CLS21, fo7's $CLS7, fo18's $CLS18, fo20's $CLS20; minority map $MAP$EXCLTXT" 0
fi
if [ "$ST21" = "reset" ] && [ "$ST7" = "reset" ] && [ "$ST18" = "reset" ] && [ "$ST20" = "persist" ]; then
	verdict STAGE_TRANSITION_RESET "vso_reset_map_${MAP}" "the VS-only draw cleared the slot read: fo21 read 0x00 for all three channels (0x69000000) instead of fo20's 0x58bf8000, fo7 read 0x00 as 0x60000000, fo18 0x50000099, fo20 0x58bf8000 on surface 1 (fo20 writes B from c0.x and G/R from immediates, so it never reads the slot). A VS-only (no-FS) draw in a submission of its own before the band's draw -- fd3's binning-branch FS state (SP_FS_LENGTH 0, FS_CTRL_REG0 0x2, FS_CTRL_REG1 0, OBJ_OFFSET 128<<16, SP_SP_CTRL BINNING) with the colour pipe off (GRAS_SC_CONTROL RB_TILING_PASS, RB_RENDER_CONTROL DISABLE_COLOR_PIPE), the band's vertices and no fragment program, CP_WAIT_FOR_IDLE, then the restore -- re-initialised the fragment state; fo21's box is $CLS21, fo7's $CLS7, fo18's $CLS18, fo20's $CLS20; minority map $MAP$EXCLTXT" 0
fi
verdict INCONCLUSIVE vso_other "the readings match neither pre-registered hypothesis: fo21 $MAJ21 ($ST21), fo7 $MAJ7 ($ST7), fo18 $MAJ18 ($ST18), fo20 $MAJ20 ($ST20). STATE_PERSISTED requires 0x69bf8000/0x60bf8000/0x50bf8099/0x58bf8000; STAGE_TRANSITION_RESET requires 0x69000000/0x60000000/0x50000099/0x58bf8000. The result does not distinguish the tested hypotheses and is not forced into one of them$EXCLTXT" 1
