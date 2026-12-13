#!/bin/sh
#
# b653 -- M6.3: does the client's quad, drawn at the PRESENT site, cover the
#         screen?
#
# b651 proved the geometry arrives intact and measured why the draw did not
# happen: the client submits 3952 log lines before this boot's first present,
# so `op2_fb_last_shown_id` was 0. b653 latches the rectangle at submit time and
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
# Usage: tools/b653-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b653-verdict.sh <tag>}
L="out/$TAG-cycle.log"
O="out/$TAG-cycle.out"
FULL_DELTA=${FULL_DELTA:-5000}

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }
SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

# ---------------------------------------------------------------- preconditions
#
# Two legitimate closures: cycle.sh's `=== captured N bytes`, or the capture
# tool's own SILENCE marker (this device goes silent with no panic -- a standing
# OPEN item -- so the second case is normal here). A file that stops mid-line
# with neither is a killed runner and its tail cannot be trusted.
#
# The marker is searched in THREE places, because where it lands depends on how
# the cycle was launched: cycle.sh's own `.out`, the capture itself, and the
# runner log when stdout was redirected. A missing marker is a claim about the
# RUNNER, so a verdict that only looks in one file refuses a good capture.
LAST=$(grep -av '^[[:space:]]*$' "$L" | tail -1)
MARK=$( { grep -a '=== captured ' "$O" 2>/dev/null
           grep -a '=== captured ' "$L" 2>/dev/null
           grep -a '=== captured ' "out/$TAG-run.log" 2>/dev/null; } | tail -1)
if [ -n "${MARK:-}" ]; then
    CLOSED=$(printf '%s' "$MARK" | sed 's/.*captured \([0-9]*\) bytes.*/\1/')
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

# ------------------------------------------------------- 0. is this b653 at all
NLAT=$(grep -ac 'b65[0-9] QUAD -- NO DRAW YET' "$L"); NLAT=${NLAT:-0}
NEXT=$(grep -ac 'b65[0-9] QUAD extent' "$L");        NEXT=${NEXT:-0}
NDRW=$(grep -ac 'b65[0-9] CLIENT QUAD ->' "$L");     NDRW=${NDRW:-0}
NWIT=$(grep -ac 'b653 client quad into surface' "$L"); NWIT=${NWIT:-0}
echo "image:   b653 latch $NLAT  extent $NEXT  draw $NDRW  witness $NWIT"
if [ "$NEXT" -eq 0 ] && [ "$NDRW" -eq 0 ] && [ "$NWIT" -eq 0 ]; then
    echo
    echo "VERDICT: NOT THE b653 KERNEL. No b653 line of any kind is here, so"
    echo "         nothing in this capture is evidence about the draw."
    exit 7
fi

# ------------------------------------------------------- 1. the latch survived
#
# A refusal here is the EXPECTED shape (b651 measured the submit is early), and
# the point of b653 is that the rectangle survives it. If the refusal line is
# absent AND no draw happened, the submit never reached the handler at all.
echo
echo "=== the latch (submit time: no destination yet, and that is fine) ==="
if [ "$NLAT" -gt 0 ]; then
    grep -a 'b65[0-9] QUAD -- NO DRAW YET' "$L" | tail -1 | sed 's/^.*OP2 KMD: /    /'
else
    echo "    no 'NO DRAW YET' line -- either the submit found a target"
    echo "    immediately (a present had already happened) or it never arrived."
fi

EXT=$(grep -a 'b65[0-9] QUAD extent' "$L" | tail -1)
if [ -n "${EXT:-}" ]; then
    echo "    $(printf '%s' "$EXT" | sed 's/^.*OP2 KMD: /    /')"
fi

# ------------------------------------------------- 2. the deferred draw happened
if [ "$NDRW" -eq 0 ]; then
    echo
    echo "VERDICT: THE LATCH WAS NEVER DRAWN. No 'b65[0-9] CLIENT QUAD ->' line."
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
echo "    $(grep -a 'b65[0-9] CLIENT QUAD ->' "$L" | tail -1 | sed 's/^.*F4b-2c: //')"
CH=$(grep -a 'b65[0-9] CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*changed \([0-9]*\)\/\([0-9]*\).*/\1/p')
TT=$(grep -a 'b65[0-9] CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*changed [0-9]*\/\([0-9]*\).*/\1/p')
FIRST=$(grep -a 'b65[0-9] CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*first 0x\([0-9a-fA-F]*\).*/\1/p')
LAND=$(grep -a 'b65[0-9] CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*fences \([0-9]*\)\/4.*/\1/p')
OUTS=$(grep -a 'b65[0-9] CLIENT QUAD ->' "$L" | tail -1 | sed -n 's/.*outside \([0-9]*\).*/\1/p')
echo "    fences ${LAND:-?}/4   window ${CH:-?}/${TT:-?}   first 0x${FIRST:-?}   outside ${OUTS:-?}"

case "${FIRST:-}" in
    ff800000) echo "    -> 0xff800000: the LATCHED program's output (b643-b646)."
              echo "       Expected -- the client's own FS is a separate problem." ;;
esac

# ------------------------------------------------------- 3. the extent witness
WIT=$(grep -a 'b653 client quad into surface' "$L" | tail -1)
if [ -z "${WIT:-}" ]; then
    echo
    echo "VERDICT: NO EXTENT WITNESS. The draw logged but the surface sample"
    echo "         did not, so the extent is unmeasured. Do not read the"
    echo "         window's 'changed' as an extent -- it is 4096 dwords."
    exit 9
fi

# ------------------------------------------- 2b. DID I BREAK THE BAND AGAIN
#
# b652's latch was armed from the submit, which precedes every band draw, so
# the BAND inherited the client's 1242x2208 and drew full-screen. The measured
# difference against b651 on the same boot shape is the discriminator:
#
#   b651  b590 before: nz 9984/43056  content x 0..1240 y 0..504
#   b652  b590 before: nz 43056/43056 content x 0..1240 y 0..2200
#
# y 0..504 is the band's 512 rows. y 0..2200 is the whole surface. This gate
# runs BEFORE the extent reading on purpose: if the band is hijacked then the
# client's draw is drawing into a surface this boot already ruined, and the
# numbers after it are not about the client.
# POPULATION IS ROWS, NOT LINES. A single `before` line is not the band's
# shape: the last one in a capture can be boot 2's first rep, taken before the
# client's UI rendered (nz 212, y 0..56), and comparing that against b651's
# 9984/504 would be a comparison of two different moments. So the gate uses
# every band line in the capture:
#
#   max y over ALL band `after` lines   must be <= 600 (the band is 512 rows)
#   at least one pair                   must read nz 9984 with y 0..504
#
# The second is the positive control that the band still draws its own
# rectangle at its own size; the first is the leak test, over the whole boot.
MAXY=$(grep -a 'b590 after:' "$L" | sed -n 's/.*y 0\.\.\([0-9]*\).*/\1/p' | sort -n | tail -1)
NP=$(( $(grep -ac 'b590 after:' "$L") ))
MATCH=$(grep -a 'b590 after:' "$L" | grep -ac 'nz 9984/43056 content x 0\.\.1240 y 0\.\.504')
echo
echo "=== band regression gate (b651's numbers must return) ==="
echo "    band 'after' lines: $NP   max content y: ${MAXY:-?}   b651-shape pairs: $MATCH"
echo "    (b651: nz 9984, y 0..504 -- the band's 512 rows, not the surface)"
if [ -z "${MAXY:-}" ]; then
    echo "    no band 'after' line -- cannot test for the leak. Refusing to"
    echo "    read the extent against an untested instrument."
    exit 14
fi
if [ "$MAXY" -gt 600 ]; then
    echo
    echo "VERDICT: THE BAND IS STILL HIJACKED. Some band draw reached y 0..$MAXY"
    echo "         on a 1242x2208 surface; the band is 512 rows, so it should"
    echo "         stop at ~504. The client's rectangle is leaking into the"
    echo "         band's draw again -- check that drawSurface()'s geometry"
    echo "         branch tests gOP2ClientGeomOn and NOT gOP2ClientQuadW."
    echo "         Nothing in this boot is a result until that is fixed."
    exit 15
fi
if [ "$MATCH" -eq 0 ]; then
    echo
    echo "VERDICT: THE BAND NO LONGER DRAWS ITS OWN RECTANGLE. No band line"
    echo "         reads nz 9984 / y 0..504, so the geometry is isolated but"
    echo "         something else changed the band. Compare against b651 before"
    echo "         reading the client's numbers."
    exit 16
fi
echo "    PASS -- $MATCH band pairs at b651's exact shape, max y $MAXY."
echo "    The latch is isolated: the band kept its own geometry."

echo
echo "=== the extent witness (nz over the WHOLE surface, sampled at stride 8) ==="
echo "    $(printf '%s' "$WIT" | sed 's/^.*OP2 FB: b653 //')"

NZ0=$(printf '%s' "$WIT" | sed -n 's/.*nz \([0-9]*\) -> .*/\1/p')
NZ1=$(printf '%s' "$WIT" | sed -n 's/.*-> \([0-9]*\) of .*/\1/p')
TOT=$(printf '%s' "$WIT" | sed -n 's/.* of \([0-9]*\) (delta.*/\1/p')
# BSD sed treats the trailing `-` of `[0-9-]` as part of a range, so the sign
# is matched by an explicit \{0,1\} group instead.
DEL=$(printf '%s' "$WIT" | sed -n 's/.*(delta \(-\{0,1\}[0-9][0-9]*\)).*/\1/p')
echo "    nz $NZ0 -> $NZ1 of $TOT   delta ${DEL:-?}   (threshold for FULL: $FULL_DELTA)"

# b653 -- THE FILL'S OWN CONTROL, AND IT COMES FIRST.
#
# The surface is blanked to ZERO and then sampled, so nz0 must read near 0. If
# it does not, the fill did not land and nz1 measures the OLD content -- which
# is precisely b652's defect, where a saturated 43056/43056 made the delta 0
# whether the quad drew the screen or wrote nothing. A verdict that proceeded
# past a non-zero nz0 would be reporting on an instrument that is not working.
if [ -z "${NZ0:-}" ] || [ "$NZ0" -gt 500 ]; then
    echo
    echo "VERDICT: THE ZERO FILL DID NOT LAND (nz0 ${NZ0:-?}). The witness is"
    echo "         therefore measuring pre-existing content, not this draw."
    echo "         This is b652's defect and it makes the delta meaningless --"
    echo "         do NOT read nz1 as coverage. Check that op2_fb_band_fill()"
    echo "         covered the whole surface (cw x ch), not the top 64 rows."
    exit 13
fi
echo "    nz0 $NZ0 -- the fill's control: PASS (the surface really was zeroed)"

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
echo "         'b65[0-9] QUAD extent' line above should read 1242x2208."
exit 12
