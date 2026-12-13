#!/bin/sh
#
# b666 -- CAN THE CLIENT-QUAD WITNESS FIRE AT ALL?
#
# WHY THIS BOOT EXISTS.
#
# b665 removed the plugin's one-shot and measured two client draws, both
# forwarded and accepted. But the kernel-side witness that actually DRAWS the
# latched client quad never ran, and the reason was arithmetic, not hardware:
#
#   gate    op2_fb_gputest_n >= OP2_FB_GPU_REPS          (8)
#   rep k   fires at vsync  op2_fb_gputest_at + k * OP2_FB_GPU_PERIOD
#                           1810 + k * 1800
#   rep 8   needs 14,410 vsync ticks
#   boot    reached vsync ~2,037 and logged `b592 rep 1 of 8`
#
# So the gate could never be satisfied, and it failed SILENTLY: the outer `if`
# was never entered, so the capture had neither a `b652 CLIENT QUAD ->` line nor
# a `b655 client quad NOT ARMED` line. "The draw did not happen" and "the draw
# was never asked for" were indistinguishable -- the defect class this project
# keeps paying for.
#
# b666 replaces the rep COUNT in that gate with OP2_FB_CLIENT_QUAD_AFTER (1):
# what the witness needs is "the band has drawn once, so there is a target and
# the pipe is alive", not "all eight capture-robustness reps are done".
#
# WHAT THIS VERDICT REFUSES TO DO
#
# It refuses to read "no CLIENT QUAD line" as "the quad wrote nothing" unless it
# has first established that the gate was REACHABLE -- i.e. that the image on
# the device is this build and that at least one rep ran. A missing line from an
# unreachable gate is a fact about the harness, not about the GPU.
#
# Usage: tools/b666-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b666-verdict.sh <tag>}
L="out/$TAG-cycle.log"

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }
SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

# ---------------------------------------------------------------- preconditions
LAST=$(grep -av '^[[:space:]]*$' "$L" | tail -1)
MARK=$( { grep -a '=== captured ' "out/$TAG-cycle.out" 2>/dev/null
           grep -a '=== captured ' "$L" 2>/dev/null
           grep -a '=== captured ' "out/$TAG-run.log" 2>/dev/null; } | tail -1)
if [ -n "${MARK:-}" ]; then
    CLOSED=$(printf '%s' "$MARK" | sed 's/.*captured \([0-9]*\) bytes.*/\1/')
    [ "$CLOSED" = "$SZ" ] || { echo "REFUSE: closed size $CLOSED != on-disk $SZ"; exit 3; }
    echo "closed:  yes (=== captured, size agrees)"
elif printf '%s' "$LAST" | grep -q 'SILENCE: the port went away'; then
    if [ -f "out/$TAG-run.log" ] && ! grep -qa '=== captured ' "out/$TAG-run.log"; then
        echo "REFUSE: the cycle is STILL RUNNING -- on-disk $SZ bytes is a PREFIX"
        exit 4
    fi
    echo "closed:  yes (SILENCE marker, and the run log closed)"
else
    echo "REFUSE: capture not closed -- no '=== captured' and no SILENCE marker"
    echo "        last line: $(printf '%s' "$LAST" | cut -c1-70)"
    exit 3
fi

NSEL=$(grep -ac 'unrecognized selector' "$L"); NSEL=${NSEL:-0}
echo "objc:    unrecognized selector x$NSEL"
[ "$NSEL" -eq 0 ] || { echo "VERDICT: void_client -- a probe is killing the client."; exit 6; }

echo
echo "=== the facts, measured from the log ==="

# 0. IS THIS THE b666 IMAGE. The change has no other visible effect, so without
# this line a b665 capture would read as a plausible b666 one -- b655 lost a
# cycle to exactly that shape. The value is printed BY the running image.
GATE=$(grep -a 'b666 gate:' "$L" | tail -1)
if [ -z "${GATE:-}" ]; then
    echo "    no 'b666 gate:' line."
    echo
    echo "VERDICT: wrong_image -- the running kernel does not carry b666, so its"
    echo "         gate is still the old one and this capture measures b665"
    echo "         again. Rebuild and reflash before reading anything below."
    exit 19
fi
echo "    build:        $(printf '%s' "$GATE" | sed 's/^.*b666 gate: //')"

# 1. IS THIS BUILD ON THE DEVICE. The gate's constant is new, so a boot without
# it cannot be evidence about the gate -- it would be b665 again.
REPS=$(grep -a 'b592 rep' "$L" | tail -1)
REPN=$(printf '%s' "${REPS:-}" | sed -n 's/.*rep \([0-9]*\) of.*/\1/p')
REPN=${REPN:-0}
echo "    reps run:     ${REPN:-0} (gate needs >= 1 after b666)"

Q=$(grep -a 'b652 CLIENT QUAD ->' "$L" | tail -1)
NA=$(grep -ac 'b655 client quad NOT ARMED' "$L"); NA=${NA:-0}
echo "    witness:      $( [ -n "${Q:-}" ] && echo "FIRED" || echo "absent" )"
echo "    not-armed:    $NA line(s)"

if [ -n "${Q:-}" ]; then
    echo "    $(printf '%s' "$Q" | sed 's/^.*F4b-2c: //')"
fi

# 2. THE REACHABILITY CHECK, BEFORE ANY READING OF THE ABSENCE.
#
# If no rep ran, `op2_fb_gputest_n` is 0, the gate is false for a reason that
# has nothing to do with the client, and the absence of the witness says
# nothing. Refusing here is the whole point of the harness.
if [ "${REPN:-0}" -eq 0 ]; then
    echo
    echo "VERDICT: gate_unreachable -- no rep ran, so op2_fb_gputest_n is 0 and"
    echo "         the witness gate was false regardless of the client. The"
    echo "         absence of a CLIENT QUAD line is a fact about this capture's"
    echo "         length, not about the GPU. Nothing here is a measurement."
    exit 20
fi

if [ -z "${Q:-}" ] && [ "$NA" -eq 0 ]; then
    echo
    echo "VERDICT: gate_skipped -- a rep ran, so the gate was reachable, and"
    echo "         yet NEITHER branch executed: no CLIENT QUAD line and no"
    echo "         NOT ARMED line. That means the outer `if` was still false,"
    echo "         so one of its other terms failed -- op2_fb_last_shown_id is"
    echo "         0, fSurface is NULL, or the witness already fired earlier"
    echo "         in the ring. Read those before blaming the client."
    exit 21
fi

if [ -z "${Q:-}" ]; then
    echo
    echo "VERDICT: not_armed -- the gate opened and the present arrived before"
    echo "         any client geometry, so the one-shot stayed armed (correctly)"
    echo "         and nothing was drawn. This is b654's race, now recorded"
    echo "         instead of swallowed. The draw is taken at the first present"
    echo "         AFTER the client submits; if that never happens in the"
    echo "         capture window, the window is the problem."
    exit 22
fi

OK=$(printf '%s' "$Q" | sed -n 's/.* ok \([0-9]*\) fences.*/\1/p')
FEN=$(printf '%s' "$Q" | sed -n 's/.* fences \([0-9]*\/4\).*/\1/p')
CHG=$(printf '%s' "$Q" | sed -n 's/.* changed \([0-9]*\/[0-9]*\).*/\1/p')
FIRST=$(printf '%s' "$Q" | sed -n 's/.* first \(0x[0-9a-fA-F]*\).*/\1/p')
OUTS=$(printf '%s' "$Q" | sed -n 's/.* outside \([0-9]*\).*/\1/p')

if [ "${OK:-}" != "1" ]; then
    echo
    echo "VERDICT: witness_refused -- the witness ran and the draw did not"
    echo "         retire (ok ${OK:-?}, fences ${FEN:-?}). A submission that is"
    echo "         accepted and does not complete is a pipe problem, and the"
    echo "         dword is not the thing to read."
    exit 23
fi

# ok 1 IS THE RETURN VALUE, NOT THE RETIREMENT. b666c printed `ok 1 fences 0/4`
# and the first version of this harness called that "the draw retires" -- the
# exact defect RULES.md warns about, a success flag read as a completion. The
# fences are the pipe's own answer; without 4/4 there is no drawn pixel to
# attribute to anything.
if [ "${FEN:-}" != "4/4" ]; then
    echo
    echo "VERDICT: witness_fired_no_retire -- the gate is open and the witness"
    echo "         ran (ok $OK), but the pipe did not retire: fences $FEN,"
    echo "         changed $CHG, extent r0-0 c0-0. So the GATE was the only"
    echo "         thing b666 fixed and it is now fixed -- but this draw"
    echo "         produced no pixels, and the reason is a submission that the"
    echo "         pipe accepted and never completed, not the gate."
    echo
    echo "         The changed figure is a second, separate reading: the TOTAL"
    echo "         not just the delta, so the target surface itself sampled as"
    echo "         empty. Check the surface's dimensions before reading the"
    echo "         dword -- a 0-total means the instrument had no surface."
    exit 24
fi

echo
echo "VERDICT: witness_fired -- the client's latched quad was drawn by the"
echo "         kernel: ok $OK, fences $FEN, changed $CHG, outside $OUTS,"
echo "         first dword $FIRST."
echo
echo "         So the gate arithmetic was the only thing blocking this path,"
echo "         and it is now open. The client's geometry reaches the GPU and"
echo "         the draw retires."
echo
echo "         WHAT IT DOES NOT SAY: that the colour is right. This draw still"
echo "         executes the boot's latched FS program (b554/b555, b664), so the"
echo "         dword is whatever that program produces -- compare it against"
echo "         page C's marker 0xff800000 before calling it a result."
exit 0
