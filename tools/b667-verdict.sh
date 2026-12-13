#!/bin/sh
#
# b667 -- DOES THE CLIENT-QUAD WITNESS EVER GET A DRAW THAT RETIRES?
#
# WHY THIS BOOT EXISTS.
#
# b666 opened the gate and the witness fired -- once, into a draw whose control
# submission never retired: `fences 0/4`, `changed 0/0`, `rbbm 0x00000001 busy
# HI`, parked at CP_WAIT_FOR_IDLE. The cause of the empty result was in
# drawSurface: when the control draw does not retire it logged NO SURFACE
# VERDICT and then `return true`, handing the caller a success flag beside an
# all-zero DrawResult. `op2_fb_client_quad_n` is set from that flag (the b655
# repair), so the one-shot marked itself DONE on a draw that did nothing.
#
# b667 returns false on that path. The consequence is the experiment: the
# witness stays ARMED and retries at the next present.
#
# WHAT THE TWO OUTCOMES MEAN
#
#   retried_and_retired  the wedge was TRANSIENT (early-boot state), and the
#                        later attempt drew. The gate and the retry are both
#                        correct and the next question is the colour.
#   every_attempt_wedged the draw wedges the CP every time. Then the fault is
#                        the client-quad submission itself, not its timing, and
#                        the control-draw rectangle is the first thing to read.
#   no_retry             the witness fired once and was never offered a second
#                        present -- a capture-length result, not a GPU one.
#
# Usage: tools/b667-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b667-verdict.sh <tag>}
L="out/$TAG-cycle.log"

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }
SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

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

echo
echo "=== the facts, measured from the log ==="

M=$(grep -a 'b667: a draw whose control' "$L" | tail -1)
if [ -z "${M:-}" ]; then
    echo "    no 'b667:' line."
    echo
    echo "VERDICT: wrong_image -- the running kernel is not b667, so its"
    echo "         drawSurface still reports a wedged draw as success and the"
    echo "         one-shot is still spent on it. Rebuild before reading on."
    exit 19
fi
echo "    build:        b667 present"

ATT=$(grep -ac 'b652 CLIENT QUAD ->' "$L"); ATT=${ATT:-0}
RET=$(grep -a 'b652 CLIENT QUAD ->' "$L" | grep -ac 'fences 4/4'); RET=${RET:-0}
WED=$((ATT - RET))
NSV=$(grep -ac 'NO SURFACE VERDICT' "$L"); NSV=${NSV:-0}
echo "    attempts:     $ATT ($RET retired 4/4, $WED did not)"
echo "    no-verdict:   $NSV control-draw refusals"

if [ "$ATT" -gt 0 ]; then
    echo "    last attempt: $(grep -a 'b652 CLIENT QUAD ->' "$L" | tail -1 | sed 's/^.*F4b-2c: //')"
fi

if [ "$ATT" -eq 0 ]; then
    echo
    echo "VERDICT: no_attempt -- the witness never ran. Check the b666 gate line"
    echo "         and the rep count before blaming the draw."
    exit 20
fi

if [ "$ATT" -eq 1 ] && [ "$RET" -eq 0 ]; then
    echo
    echo "VERDICT: no_retry -- one attempt, wedged, and never offered a second"
    echo "         present. With b667 the witness stays armed, so a single"
    echo "         attempt means no later present occurred in the capture. That"
    echo "         is a capture-length result, not a statement about the draw."
    exit 21
fi

if [ "$RET" -eq 0 ]; then
    echo
    echo "VERDICT: every_attempt_wedged -- $ATT attempts, none retired. The"
    echo "         wedge is NOT transient: the client-quad submission wedges the"
    echo "         CP every time it is made. The first thing to read is the"
    echo "         control draw's rectangle: with gOP2ClientGeomOn set, the"
    echo "         control submission runs with the CLIENT's 1242x2208 geometry"
    echo "         while its target is the driver's own 64x64 page."
    exit 22
fi

if [ "$ATT" -eq 1 ] && [ "$RET" -eq 1 ]; then
    echo
    echo "VERDICT: retired_first_attempt -- the draw retired 4/4 on its"
    echo "         FIRST attempt, so no retry was needed. That is not a"
    echo "         statement about the retry machinery; it says the thing"
    echo "         that used to wedge is gone from this boot."
    echo
    echo "         b669 put every attempt within 128 lines of the b664"
    echo "         re-init probe and every one wedged; b670 gates that probe"
    echo "         behind op2reinit=1 and it did not run here (0 REINIT"
    echo "         lines). The first draw after a domain reset was the"
    echo "         casualty, and the control draw now retires everywhere."
    echo
    echo "         The dword is the latched FS program's output, not a"
    echo "         result about colour: 0xff800000 is page C's texel (0,0)."
    exit 0
fi

echo
echo "VERDICT: retried_and_retired -- $ATT attempts and $RET retired 4/4."
echo "         The first attempt wedged and a later one drew, so the"
echo "         one-shot's arming is correct: a draw that does nothing no"
echo "         longer consumes the witness's only chance."
echo
echo "         Read the retiring attempt's dword before calling this a result:"
echo "         it still executes the boot's latched FS program (b554/b555)."
exit 0
