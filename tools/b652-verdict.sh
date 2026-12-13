#!/bin/sh
#
# b652 -- M6.3: does the client's quad, drawn at the PRESENT site, cover the
#         screen?
#
# b651 proved the geometry arrives intact and measured why the draw did not
# happen: the client submits 3952 log lines before this boot's first present,
# so `op2_fb_last_shown_id` was 0. b652 latches the rectangle at submit time and
# draws it once, after the band's reps, where the id is real.
#
# THE DISCRIMINATOR IS QUANTITATIVE, and it has to be, because `changed` cannot
# answer this question: drawSurface()'s window is box*box with box capped at
# A306_DRAW_BOX_MAX (64), so `changed` says "fragments were produced" and never
# "the quad is 1242x2208". The extent witness is the nz delta over the WHOLE
# surface, sampled at stride 8:
#
#   a full-screen quad moves almost every sample   delta ~ tens of thousands
#   a 64x64 corner moves at most 8x8 = 64 samples  delta < 100
#
# FULL_DELTA is the line between them, and it is deliberately far from both.
#
# Usage: tools/b652-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b652-verdict.sh <tag>}
L="out/$TAG-cycle.log"
O="out/$TAG-cycle.out"
FULL_DELTA=${FULL_DELTA:-5000}

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }
SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

# ---------------------------------------------------------------- preconditions
LAST=$(grep -av '^[[:space:]]*$' "$L" | tail -1)
if grep -qa '=== captured ' "$O" 2>/dev/null; then
    CLOSED=$(grep -a '=== captured ' "$O" | tail -1 | sed 's/.*captured \([0-9]*\) bytes.*/\1/')
    [ "$CLOSED" = "$SZ" ] || { echo "REFUSE: closed size $CLOSED != on-disk $SZ"; exit 3; }
    echo "closed:  yes (=== captured, size agrees)"
elif printf '%s' "$LAST" | grep -q 'SILENCE: the port went away'; then
    echo "closed:  yes (capture tool's SILENCE marker -- its own last write)"
else
    echo "REFUSE: capture not closed -- no '=== captured' and no SILENCE marker"
    echo "        last line: $(printf '%s' "$LAST" | cut -c1-70)"
    exit 3
fi

PANIC=$(grep -a 'OP2 PANIC' "$L" | grep -avc 'hard boot cap'); PANIC=${PANIC:-0}
CAPS=$(grep -ac 'hard boot cap' "$L"); CAPS=${CAPS:-0}
echo "health:  panic(non-cap) $PANIC   cap resets $CAPS"
[ "$PANIC" -eq 0 ] || { echo "REFUSE: a real panic -- read it before this verdict"; exit 5; }

NSEL=$(grep -ac 'unrecognized selector' "$L"); NSEL=${NSEL:-0}
echo "objc:    unrecognized selector x$NSEL"
[ "$NSEL" -eq 0 ] || { echo "VERDICT: FAIL -- a probe is still killing the client."; exit 6; }

# ------------------------------------------------------- 0. is this b652 at all
NLAT=$(grep -ac 'b652 QUAD -- NO DRAW YET' "$L"); NLAT=${NLAT:-0}
NEXT=$(grep -ac 'b652 QUAD extent' "$L");        NEXT=${NEXT:-0}
NDRW=$(grep -ac 'b652 CLIENT QUAD ->' "$L");     NDRW=${NDRW:-0}
NWIT=$(grep -ac 'b652 client quad into surface' "$L"); NWIT=${NWIT:-0}
echo "image:   b652 latch $NLAT  extent $NEXT  draw $NDRW  witness $NWIT"
if [ "$NEXT" -eq 0 ] && [ "$NDRW" -eq 0 ] && [ "$NWIT" -eq 0 ]; then
    echo
    echo "VERDICT: NOT THE b652 KERNEL. No b652 line of any kind is here, so"
    echo "         nothing in this capture is evidence about the draw."
    exit 7
fi

# ------------------------------------------------------- 1. the latch survived
#
# A refusal here is the EXPECTED shape (b651 measured the submit is early), and
# the point of b652 is that the rectangle survives it. If the refusal line is
# absent AND no draw happened, the submit never reached the handler at all.
echo
echo "=== the latch (submit time: no destination yet, and that is fine) ==="
if [ "$NLAT" -gt 0 ]; then
    grep -a 'b652 QUAD -- NO DRAW YET' "$L" | tail -1 | sed 's/^.*OP2 KMD: /    /'
else
    echo "    no 'NO DRAW YET' line -- either the submit found a target"
    echo "    immediately (a present had already happened) or it never arrived."
fi

EXT=$(grep -a 'b652 QUAD extent' "$L" | tail -1)
if [ -n "${EXT:-}" ]; then
    echo "    $(printf '%s' "$EXT" | sed 's/^.*OP2 KMD: /    /')"
fi

# ------------------------------------------------- 2. the deferred draw happened
if [ "$NDRW" -eq 0 ]; then
    echo
    echo "VERDICT: THE LATCH WAS NEVER DRAWN. No 'b652 CLIENT QUAD ->' line."
    echo "         That line prints unconditionally from the draw entry point,"
    echo "         so its absence means the present-site block never fired."
    echo "         Check, in this order:"
    echo "           - op2gt=1 in the cmdline (it arms op2_fb_gputest_at)"
    echo "           - 'b592 rep N of 40' reached N=40 (the block is gated on"
    echo "             op2_fb_gputest_n >= OP2_FB_GPU_REPS)"
    echo "           - at least one 'present #N surf' AFTER those reps"
    echo "           - the band's own lines, to prove presents kept coming"
    echo "         Band reps seen: $(grep -ac 'b592 rep ' "$L")"
    echo "         Presents seen:  $(grep -ac 'OP2 FB: present #' "$L")"
    exit 8
fi

echo
echo "=== the deferred draw ==="
echo "    $(grep -a 'b652 CLIENT QUAD ->' "$L" | tail -1 | sed 's/^.*F4b-2c: //')"
CH=$(grep -a 'b652 CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*changed \([0-9]*\)\/\([0-9]*\).*/\1/p')
TT=$(grep -a 'b652 CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*changed [0-9]*\/\([0-9]*\).*/\1/p')
FIRST=$(grep -a 'b652 CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*first 0x\([0-9a-fA-F]*\).*/\1/p')
LAND=$(grep -a 'b652 CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*fences \([0-9]*\)\/4.*/\1/p')
OUTS=$(grep -a 'b652 CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*outside \([0-9]*\).*/\1/p')
echo "    fences ${LAND:-?}/4   window ${CH:-?}/${TT:-?}   first 0x${FIRST:-?}   outside ${OUTS:-?}"

case "${FIRST:-}" in
    ff800000) echo "    -> 0xff800000: the LATCHED program's output (b643-b646)."
              echo "       Expected -- the client's own FS is a separate problem." ;;
esac

# ------------------------------------------------------- 3. the extent witness
WIT=$(grep -a 'b652 client quad into surface' "$L" | tail -1)
if [ -z "${WIT:-}" ]; then
    echo
    echo "VERDICT: NO EXTENT WITNESS. The draw logged but the surface sample"
    echo "         did not, so the extent is unmeasured. Do not read the"
    echo "         window's 'changed' as an extent -- it is 4096 dwords."
    exit 9
fi

echo
echo "=== the extent witness (nz over the WHOLE surface, sampled at stride 8) ==="
echo "    $(printf '%s' "$WIT" | sed 's/^.*OP2 FB: b652 //')"

NZ0=$(printf '%s' "$WIT" | sed -n 's/.*nz \([0-9]*\) -> .*/\1/p')
NZ1=$(printf '%s' "$WIT" | sed -n 's/.*-> \([0-9]*\) of .*/\1/p')
TOT=$(printf '%s' "$WIT" | sed -n 's/.* of \([0-9]*\) (delta.*/\1/p')
# BSD sed treats the trailing `-` of `[0-9-]` as part of a range, so the sign
# is matched by an explicit \{0,1\} group instead.
DEL=$(printf '%s' "$WIT" | sed -n 's/.*(delta \(-\{0,1\}[0-9][0-9]*\)).*/\1/p')
echo "    nz $NZ0 -> $NZ1 of $TOT   delta ${DEL:-?}   (threshold for FULL: $FULL_DELTA)"

if [ -z "${DEL:-}" ]; then
    echo
    echo "VERDICT: could not parse the delta -- read the line above by hand."
    exit 10
fi

if [ "$DEL" -lt 0 ]; then
    echo
    echo "VERDICT: THE SURFACE LOST CONTENT (delta $DEL). A draw cannot reduce"
    echo "         nz. Either the sentinel fill covered live pixels (nz counts"
    echo "         NONZERO, so writing 0xa5a5a5a5 cannot lower it) or the"
    echo "         sampling changed between the two reads. Read the raw line."
    exit 11
fi

if [ "$DEL" -ge "$FULL_DELTA" ]; then
    echo
    echo "VERDICT: THE CLIENT'S QUAD COVERS THE SURFACE. The vertices b650"
    echo "         carried, drawn at the present site, moved ${DEL} of ${TOT}"
    echo "         samples -- a corner would have moved at most 64. The"
    echo "         rasteriser geometry followed the vertex page, so b589's rule"
    echo "         holds for this draw too."
    echo
    echo "         What this still does NOT say: the program that ran is the one"
    echo "         latched at the boot's first draw (M6.3's program half is"
    echo "         closed), so the colour is not ca_uber_fragment_lp0_cp0_fo1."
    echo "         Extent and geometry are solved; the shader is not."
    exit 0
fi

echo
echo "VERDICT: THE DRAW LANDED BUT THE EXTENT DID NOT. delta ${DEL} of ${TOT}"
echo "         samples is corner-sized, not screen-sized. The draw submitted"
echo "         and produced fragments; what did not follow is the geometry."
echo "         Check that drawSurface()'s geometry branch (:24189) took the"
echo "         gOP2ClientQuadW/H case and not the 64x64 default -- the"
echo "         'b652 QUAD extent' line above should read 1242x2208."
exit 12
