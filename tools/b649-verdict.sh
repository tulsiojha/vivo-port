#!/bin/sh
#
# b649 -- the boot that has to do two things at once:
#
#   1. prove the plugin no longer kills backboardd, and
#   2. record the pipeline's vertex layout, which b648 never reached.
#
# It is one boot because the two are the same event: the crash sat immediately
# above the recording code, so a `PIPE ... vstride` line can only exist in a
# capture where the send that used to throw was not made. That line is the
# POSITIVE discriminator -- it distinguishes "the new binary is on the device"
# from "the old binary is on the device and the client happened not to build a
# pipeline", which no absence-based check can do.
#
# Usage: tools/b649-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b649-verdict.sh <tag>}
L="out/$TAG-cycle.log"
O="out/$TAG-cycle.out"

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }

SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

# ---------------------------------------------------------------- preconditions
#
# A capture that was not closed is a capture whose tail may be missing, and the
# lines this verdict reads are near the end. There are TWO legitimate closures
# and they must not be conflated with truncation:
#
#   - `=== captured N bytes` written by cycle.sh, with N equal to the file size;
#   - the capture tool's own terminal marker, `##### SILENCE: the port went
#     away #####`, which it writes when the tty disappears. That is the tool's
#     LAST write and it exits afterwards, so the bytes on disk are the bytes it
#     produced -- the boot stopped, the file did not.
#
# This device goes silent with no panic (see MEMORY, OPEN), so the second case
# is normal here and not a defect. What is NOT acceptable is a file that stops
# mid-line with neither marker, which is what a killed runner leaves.
LAST=$(grep -av '^[[:space:]]*$' "$L" | tail -1)
if grep -qa '=== captured ' "$O" 2>/dev/null; then
    CLOSED=$(grep -a '=== captured ' "$O" | tail -1 | sed 's/.*captured \([0-9]*\) bytes.*/\1/')
    [ "$CLOSED" = "$SZ" ] || {
        echo "REFUSE: closed size $CLOSED != on-disk $SZ"; exit 3; }
    echo "closed:  yes (=== captured, size agrees)"
elif printf '%s' "$LAST" | grep -q 'SILENCE: the port went away'; then
    echo "closed:  yes (capture tool's SILENCE marker -- its own last write)"
else
    echo "REFUSE: capture not closed -- no '=== captured' line in $O and no"
    echo "        SILENCE marker. A file that stops mid-line is a killed"
    echo "        runner, and its tail cannot be trusted."
    echo "        last line: $(printf '%s' "$LAST" | cut -c1-70)"
    exit 3
fi

# The plugin's own class-install marker. Its absence means the bundle did not
# load, which is a different world from "it loaded and recorded nothing".
MK=$(grep -ac 'b648 M6.3n PIPE --' "$L"); MK=${MK:-0}
echo "marker:  class-install x$MK"
if [ "$MK" -eq 0 ]; then
    echo "REFUSE: the plugin did not load -- this capture cannot say anything"
    echo "        about either the crash or the descriptor. Check that the"
    echo "        system flash actually delivered the bundle."
    exit 4
fi

# `OP2 PANIC: "hard boot cap N s reached"` fires on EVERY boot that reaches its
# cap, so counting it as a panic makes a green boot and a crash read alike.
PANIC=$(grep -a 'OP2 PANIC' "$L" | grep -avc 'hard boot cap'); PANIC=${PANIC:-0}
CAPS=$(grep -ac 'hard boot cap' "$L"); CAPS=${CAPS:-0}
echo "health:  panic(non-cap) $PANIC   cap resets $CAPS"
[ "$PANIC" -eq 0 ] || { echo "REFUSE: a real panic -- read it before this verdict"; exit 5; }

# ------------------------------------------------------- 1. is backboardd alive
#
# The b648 failure, stated as a criterion. `unrecognized selector` is produced
# by the ObjC runtime, not by us, so it cannot fire on the normal path: it is
# either absent or it is the defect.
NSEL=$(grep -ac 'unrecognized selector' "$L"); NSEL=${NSEL:-0}
echo "objc:    unrecognized selector x$NSEL"
if [ "$NSEL" -ne 0 ]; then
    echo
    echo "=== the selector(s) ==="
    grep -a 'unrecognized selector' "$L" |
        sed 's/^.*|backboardd| *//' | sort | uniq -c | sort -rn | head -6
    echo
    echo "VERDICT: FAIL -- a probe is still sending a selector its object does"
    echo "         not implement. The client is being killed by the instrument."
    echo "         Note WHICH selector: a different one is a different defect."
    exit 6
fi

# ------------------------------------------------- 2. did the client make a surface
#
# The band draw is gated on `op2_fb_last_shown_id != 0`, which only present()'s
# copy path writes. No surface means no copy means no band, so this is read
# BEFORE the draw counts -- otherwise "0 draws" would be reported as a GPU
# result when it is a surface result.
SURF=$(grep -a 'b478 census' "$L" | sed -n 's/.*census #[0-9]* \([0-9]*\) surfaces.*/\1/p' | sort -n | tail -1)
SURF=${SURF:-}
echo "surface: client surfaces ${SURF:-<no census line>}"
if [ -z "$SURF" ]; then
    echo "REFUSE: no census line -- cannot tell 0 surfaces from a boot that"
    echo "        never got as far as the census."
    exit 7
fi
if [ "$SURF" -eq 0 ]; then
    SW=$(grep -a 'FB SW: swap=' "$L" | tail -1 | sed -n 's/.*swap=\([0-9]*\) begin=\([0-9]*\).*/\1\/\2/p')
    echo "swap:    swap/begin ${SW:-?}"
    echo
    echo "VERDICT: the client still created NO render surface. The crash is"
    echo "         gone, so the plugin is not killing backboardd any more, but"
    echo "         something else is stopping the client before its first"
    echo "         surface. Do NOT read the draw counts below as a GPU result."
    grep -a 'b526 ring draw' "$L" | wc -l | sed 's/^/         band draws: /'
    exit 8
fi

# ------------------------------------------------------------ 3. the increment
RING=$(grep -ac 'b526 ring draw' "$L"); RING=${RING:-0}
PIPE=$(grep -ac 'PIPE [0-9]* vstride\|PIPE [0-9]* NO vertexDescriptor' "$L"); PIPE=${PIPE:-0}
SW=$(grep -a 'FB SW: swap=' "$L" | tail -1 | sed -n 's/.*swap=\([0-9]*\) begin=\([0-9]*\) end_ok=\([0-9]*\).*/\1\/\2\/\3/p')
CP=$(grep -a 'FB CP: copy=' "$L" | tail -1 | sed -n 's/.*copy=\([0-9]*\).*/\1/p')
if [ -n "${SW:-}" ]; then
    echo "swap:    swap/begin/end_ok $SW"
else
    echo "swap:    NOT IN THIS CAPTURE (the FB SW readout prints on a 600-tick"
    echo "         period and this boot went silent before one landed)"
fi
if [ -n "${CP:-}" ]; then
    echo "copy:    $CP"
else
    echo "copy:    NOT IN THIS CAPTURE (same reason -- absence here is not a zero)"
fi
echo "draws:   band $RING"
echo "recorded: pipelines $PIPE"

if [ "$PIPE" -eq 0 ]; then
    echo
    echo "VERDICT: INCONCLUSIVE, and the reason is a limit of this capture, not"
    echo "         of the boot. No crash and no PIPE line is consistent with"
    echo "         BOTH 'the fixed binary ran and the client built no pipeline'"
    echo "         and 'the old binary ran and never reached the send'. The"
    echo "         device needs a per-build marker before this can be told."
    echo "         What IS established: the boot survived, $SURF surface(s),"
    echo "         $RING band draw(s)."
    exit 9
fi

echo
echo "=== the descriptor, as the client stated it ==="
grep -a 'PIPE [0-9]* vstride\|PIPE [0-9]* NO vertexDescriptor\|PIPE layout\|PIPE attr' "$L" |
    sed 's/^.*OP2 METAL: //' | head -40

echo
echo "=== the draw it belongs to ==="
grep -a 'DRAW indexed\|DRAW type=' "$L" | sed 's/^.*OP2 METAL: //' | head -6

echo
echo "VERDICT: LANDED. A PIPE line cannot print without passing the send that"
echo "         terminated backboardd in b648, so the new binary is on the device"
echo "         AND the client built a pipeline through the overridden method."
echo "         Both halves of b648's failure are answered in one capture."
exit 0
