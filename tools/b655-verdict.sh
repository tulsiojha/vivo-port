#!/bin/sh
#
# b655 -- does the DECLARE select the program the pipe executes?
#
# WHY THIS BOOT EXISTS: b654 COULD NOT ANSWER IT.
#
# b654 declared fo4 and read 0xff800000. That was reported as "the pipe still
# executes fo1, so the program is closed from a fifth direction". Three things
# in b654's own capture say that reading is not available:
#
#   1. THE CLIENT'S QUAD NEVER DREW. The one-shot's witness reads
#      `nz 0 -> 0 of 43056 (delta 0)`, and there is no `b652 CLIENT QUAD ->`
#      line anywhere in 1,142,562 bytes. The client's own line, at 4689, says
#      `NO DRAW YET ... the extent above is LATCHED`. The first present came
#      at 1643 -- 3,046 lines BEFORE the submit -- so the draw refused on an
#      empty latch and the one-shot marked itself done anyway. b651/b652/b653
#      had the opposite ordering and drew; b654 lost the race.
#
#   2. THE DWORDS THE VERDICT READ ARE THE BAND'S. `control histogram` is
#      emitted by the band's draws, and the band runs kOp2FsProgs[4] by an
#      OVERRIDE (`gOP2BandProg = A306_BAND_PROG_FRAGCOORD`), not by the
#      declare. b654 changed `gOP2FsProg`. Those are different variables, and
#      no draw in that boot sampled the one b654 moved.
#
#   3. THE CAPTURE IS ARM-FOR-ARM IDENTICAL TO b653's. All 60 sampled arms
#      carry the same dwords in both boots. A boot that cannot be told from a
#      no-op is not a measurement of anything.
#
# So the program question stands at four directions (b643 bytes, b644 address,
# b645 in-stream address, b646 CP_LOAD_STATE) and not five -- and every one of
# those four read the band too.
#
# THE NEW DISCRIMINATOR: fo3, a CONSTANT.
#
# fo4 is `mul r1.x, r0.x, c2.x` -- so with r0 = (0,0) it samples texel (0,0),
# which is bit-for-bit what fo1's constant UV produces. "fo1 executed" and "fo4
# executed with a zero coordinate" are therefore ONE READING, and the
# coordinate is the thing under suspicion. b654's criterion could not fail.
#
# fo3 is kIr3FsTelltale: constant 0xffbf8040, no register read at all. Nothing
# a missing input can flatten. So:
#
#   0xffbf8040  the declare selects and the pipe executes it
#               -> the program was never closed; the coordinate is the fault
#   0xff800000  the declare does not select, and b554 needs a new cause
#
# THIS VERDICT REFUSES RATHER THAN INTERPRETS. Every one of the three b654
# defects above produced a number that looked like an answer. So a missing
# client-quad line is exit 11, not "no dword".
#
# Usage: tools/b655-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b655-verdict.sh <tag>}
L="out/$TAG-cycle.log"
O="out/$TAG-cycle.out"

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }
SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

# ---------------------------------------------------------------- preconditions
LAST=$(grep -av '^[[:space:]]*$' "$L" | tail -1)
MARK=$( { grep -a '=== captured ' "$O" 2>/dev/null
           grep -a '=== captured ' "$L" 2>/dev/null
           grep -a '=== captured ' "out/$TAG-run.log" 2>/dev/null; } | tail -1)
if [ -n "${MARK:-}" ]; then
    CLOSED=$(printf '%s' "$MARK" | sed 's/.*captured \([0-9]*\) bytes.*/\1/')
    [ "$CLOSED" = "$SZ" ] || { echo "REFUSE: closed size $CLOSED != on-disk $SZ"; exit 3; }
    echo "closed:  yes (=== captured, size agrees)"
elif printf '%s' "$LAST" | grep -q 'SILENCE: the port went away'; then
    # A SILENCE marker is not proof the cycle finished: the port can come back,
    # so the marker appears mid-stream. Only `=== captured` is written once, at
    # the end, by cycle.sh.
    if [ -f "out/$TAG-run.log" ] && ! grep -qa '=== captured ' "out/$TAG-run.log"; then
        echo "REFUSE: the cycle is STILL RUNNING (run log has no '=== captured')."
        echo "        On-disk $SZ bytes is a PREFIX, not the capture."
        exit 4
    fi
    echo "closed:  yes (capture tool's SILENCE marker, and the run log closed)"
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

# ------------------------------------------- 1. did the PLUGIN half land
#
# `prog 3` is the positive evidence that the system flash put the new bundle on
# the device. Anything else means fo3 was never named and nothing below is
# evidence about the declare.
DECL=$(grep -a 'b554 DECLARE' "$L" | tail -1)
echo
echo "=== plugin half: which program the declare selected ==="
if [ -z "${DECL:-}" ]; then
    echo "    NO DECLARE LINE -- the plugin did not declare at +load."
    exit 8
fi
echo "    $(printf '%s' "$DECL" | sed 's/^.*F4b-2a: //')"
DPROG=$(printf '%s' "$DECL" | sed -n 's/.*-> prog \([0-9]*\),.*/\1/p')
if [ -z "${DPROG:-}" ]; then
    echo
    echo "VERDICT: COULD NOT PARSE THE DECLARE's PROGRAM INDEX. Refusing rather"
    echo "         than defaulting to a number: that is how b654's verdict"
    echo "         printed the right answer for the wrong reason."
    exit 17
fi
if [ "$DPROG" != "3" ]; then
    echo
    echo "VERDICT: THE OLD BUNDLE IS STILL ON THE DEVICE (prog $DPROG, want 3)."
    echo "         The system flash did not land, so fo3 never ran and this boot"
    echo "         says nothing about the declare. Re-flash before reading on."
    exit 9
fi
echo "    PASS -- prog 3 = ca_uber_fragment_lp0_cp0_fo3 (kIr3FsTelltale)."

# ------------------------------------------- 2. DID THE CLIENT'S QUAD DRAW
#
# This is b654's defect encoded as a refusal. A present that arrives before the
# client submits must leave the one-shot armed; if it did not, there is no draw
# in this capture and no dword here is about the declare.
Q=$(grep -a 'b652 CLIENT QUAD -> surface' "$L" | tail -1)
NOTARMED=$(grep -ac 'b655 client quad NOT ARMED' "$L"); NOTARMED=${NOTARMED:-0}
echo
echo "=== precondition: the client's quad has to have been drawn ==="
echo "    not-armed lines: $NOTARMED  (expected 1 if the submit came late)"
if [ -z "${Q:-}" ]; then
    echo
    echo "VERDICT: THE CLIENT'S QUAD NEVER DREW -- refuse. There is no"
    echo "         'b652 CLIENT QUAD ->' line, so nothing in this capture is a"
    echo "         measurement of the declared program. This is exactly b654,"
    echo "         and reading its band histograms as if they were the quad is"
    echo "         how b654 became a 'fifth direction' it was not."
    echo
    echo "         If the 'not armed' line is present, the repair worked (the"
    echo "         one-shot stayed armed) and the draw was simply never reached"
    echo "         -- a boot-cap problem, not a GPU one."
    exit 11
fi
echo "    $(printf '%s' "$Q" | sed 's/^.*F4b-2c: //')"

OK=$(printf '%s' "$Q" | sed -n 's/.* ok \([0-9]*\) fences.*/\1/p')
FIRST=$(printf '%s' "$Q" | sed -n 's/.* first \(0x[0-9a-fA-F]*\) outside.*/\1/p')
CHANGED=$(printf '%s' "$Q" | sed -n 's/.* changed \([0-9]*\/[0-9]*\).*/\1/p')
if [ "${OK:-}" != "1" ]; then
    echo
    echo "VERDICT: THE DRAW WAS REFUSED OR INCOMPLETE (ok ${OK:-?}). Read the"
    echo "         line above: a fences count below 4/4 is a pipe that did not"
    echo "         retire, which is a different failure than a wrong dword."
    exit 12
fi
if [ -z "${FIRST:-}" ]; then
    echo
    echo "VERDICT: COULD NOT PARSE THE QUAD's FIRST DWORD. Refusing."
    exit 17
fi
echo "    changed $CHANGED, first dword $FIRST"

# ------------------------------------------- 3. THE DISCRIMINATOR
#
# 0xffbf8040 is kIr3FsTelltale's constant. It reads no register, so no missing
# input can turn it into anything else. That is the whole point: b654's fo4
# degenerates to (0,0) whenever r0 is zero, which is the hypothesis under test,
# so its criterion had one reading for two worlds.
echo
echo "=== the discriminator: the dword the declared program wrote ==="
case "${FIRST}" in
    0xffbf8040)
        echo
        echo "VERDICT: THE DECLARE SELECTS THE PROGRAM THE PIPE EXECUTES."
        echo "         0xffbf8040 is kIr3FsTelltale's constant, and it is on the"
        echo "         client's own surface after the client's own draw."
        echo
        echo "         So the program lever was NEVER closed. b643-b646 and"
        echo "         b654 all read (0,0) because every one of those programs"
        echo "         either ignores r0 (fo1) or degenerates to (0,0) when r0 is"
        echo "         zero (fo4) -- and a zero r0 is the hypothesis, not the"
        echo "         control. A criterion that cannot separate its two worlds"
        echo "         is not a criterion, and four boots read it as one."
        echo
        echo "         WHAT IS NOW OPEN: the fragment coordinate. r0 is (0,0)"
        echo "         for this draw with RB_RENDER_CONTROL.COORD_MASK = 0x3c000"
        echo "         (b642) and GRAS_CL_CLIP_CNTL bits 23/24 (b654) both set."
        echo "         The next question is what else gates it -- and it is a"
        echo "         question about the RASTERISER's inputs, not the SP's."
        exit 0 ;;
    0xff800000)
        echo
        echo "VERDICT: THE DECLARE DID NOT SELECT. (0,0) is texel (0,0), which"
        echo "         fo3 cannot produce from any input -- it has no input."
        echo
        echo "         So gOP2FsProg was 3 (the DECLARE line above says so) and"
        echo "         the pipe executed something else. b554 measured the"
        echo "         opposite on this same mechanism, so the difference between"
        echo "         b554 and now is the thing to find -- most likely the"
        echo "         per-draw page write in drawPrepare(), which places"
        echo "         kOp2FsProgs[gOP2FsProg].prog on the page for EVERY draw."
        echo "         If that write is what the SP sees, the declare is not a"
        echo "         lever at all and b554's 0x80808080 needs re-reading."
        exit 13 ;;
    *)
        echo
        echo "VERDICT: UNRECOGNISED DWORD ${FIRST}. Not fo3's constant and not"
        echo "         the (0,0) branch, so read the quad line and the histogram"
        echo "         by hand before concluding anything. This is the one case"
        echo "         where new information is likely rather than a defect."
        exit 14 ;;
esac
