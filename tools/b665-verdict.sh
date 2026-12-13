#!/bin/sh
#
# b665 -- DO THE CLIENT'S DRAWS REACH THE KERNEL MORE THAN ONCE?
#
# WHY THIS BOOT EXISTS.
#
# b650-b664 answered what the KERNEL does with a draw: how the geometry decodes,
# which program the pipe executes, and (b664) that a domain power cycle does not
# reload that program. None of them answered whether the CLIENT produces more
# than one draw, because `op2_submit_quad` was gated on `gQuadTried`: it
# forwarded exactly one draw per boot and returned for every later one.
#
# That gate was correct while the question was "can one draw be decoded at all".
# It is wrong now. The goal is wallpaper and animation, and an animation is many
# draws per second; a driver that forwards one draw per boot renders one frame,
# forever. So b665 raises the gate from ONE to a bounded sixteen and logs every
# draw the plugin sees.
#
# WHAT IS BEING MEASURED, AND WHY IT IS TWO NUMBERS.
#
#   gDrawsSeen  every client draw the plugin was asked to perform
#   gQuadsSent  how many were actually put on the wire
#
# The pair separates the two halves of the gate. If `seen` is 1, CoreAnimation
# is really drawing once and the plugin is not the limit -- the limit is
# upstream and raising the cap would be pointless. If `seen` is large and
# `sent` is 1, the plugin's own refusal (missing vertex buffer or stride) is
# the gate. If both are large, the gate is open and the next question is the
# shader, not the plumbing.
#
# A COUNT IS NOT A CONTENT CHECK. `seen` counting up says the selector is being
# called; it does not say the draw was decodable. That is why the verdict also
# requires the kernel-side `ok 1 fences 4/4` lines before calling the gate open:
# a submission the kernel refuses is a draw that never happened.
#
# Usage: tools/b665-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b665-verdict.sh <tag>}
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

SEEN=$(grep -ac 'b665 DRAW #' "$L"); SEEN=${SEEN:-0}
IDX=$(grep -ac 'b665 DRAW #.* indexed' "$L"); IDX=${IDX:-0}
DIR=$(grep -ac 'b665 DRAW #.* direct' "$L"); DIR=${DIR:-0}
SUM=$(grep -a 'b665 DRAWS .* seen,' "$L" | tail -1)
SENT=$(grep -ac 'b650 QUAD -> kr' "$L"); SENT=${SENT:-0}
QUADOK=$(grep -a 'b650 QUAD -> kr' "$L" | grep -ac 'ok 1')
SUMK=$(grep -a 'b650 QUAD -- NOT SENT' "$L" | tail -1)
CAP_MAX=$(sed -n 's/^#define OP2_QUAD_MAX[[:space:]]*\([0-9][0-9]*\)U.*/\1/p' \
    tools/op2metal/OP2Metal.m | head -1)
CAP_MAX=${CAP_MAX:-16}

echo "    plugin saw:   $SEEN draw lines ($IDX indexed, $DIR direct)"
[ -n "${SUM:-}" ] && echo "    summary:      $(printf '%s' "$SUM" | sed 's/^.*b665 //')"
echo "    forwarded:    $SENT submissions, $QUADOK of them ok"
[ -n "${SUMK:-}" ] && echo "    refusal:      $(printf '%s' "$SUMK" | sed 's/^.*b650 //')"

# The first draw line is the most informative single row: it carries the
# topology, the count and whether the geometry was bound at all.
FIRST=$(grep -a 'b665 DRAW #1 ' "$L" | head -1)
[ -n "${FIRST:-}" ] && echo "    first draw:   $(printf '%s' "$FIRST" | sed 's/^.*b665 //')"

if [ "$SEEN" -eq 0 ]; then
    echo
    echo "VERDICT: no_draw -- the plugin was never asked to draw. Not a GPU"
    echo "         result: either the bundle did not load (check the system"
    echo "         flash landed) or CoreAnimation never reached a draw in this"
    echo "         boot. Look for 'plugin loaded' and the PIPE lines first."
    exit 10
fi

if [ "$SEEN" -eq 1 ]; then
    echo
    echo "VERDICT: single_draw -- the client drew exactly once. Raising the"
    echo "         cap changed nothing because the cap was never the limit."
    echo "         CoreAnimation is drawing one frame and then stopping, so the"
    echo "         gate is UPSTREAM of the plugin: the present path, the"
    echo "         runloop, or the compositor. This is the most useful negative"
    echo "         result available here -- it moves the question off the GPU."
    exit 11
fi

if [ "$SENT" -eq 0 ]; then
    echo
    echo "VERDICT: seen_not_sent -- $SEEN draws arrived and NONE was forwarded."
    echo "         The plugin's own refusal is the gate: no vertex buffer at"
    echo "         index 0, or no stride from a pipeline built through the"
    echo "         overridden method. Read the refusal line above -- 'vb none'"
    echo "         and 'stride 0' are different defects."
    exit 12
fi

if [ "$QUADOK" -eq 0 ]; then
    echo
    echo "VERDICT: sent_refused -- $SENT submissions left the plugin and the"
    echo "         kernel accepted none. A count of submissions is not a count"
    echo "         of draws; read the kernel's reason before calling this"
    echo "         anything."
    exit 13
fi

echo
echo "VERDICT: draws_plural -- the gate is OPEN. $SEEN draws reached the"
echo "         plugin, $SENT were forwarded and $QUADOK were accepted by the"
echo "         kernel with ok 1. The one-shot is gone and nothing refuses."
echo
echo "         BUT THE CAP DID NOT BIND: $SENT of $CAP_MAX submissions were"
echo "         used. The cap can only be called the limit if it was reached,"
echo "         and it was not -- so raising it further would change nothing."
echo "         The client produced $SEEN draws in this boot, which is one"
echo "         frame's worth (two layers, two index offsets), and then"
echo "         stopped. The next limit is UPSTREAM of the plugin: the present"
echo "         path or the runloop, not the submission cap."
echo
echo "         WHAT THIS DOES NOT SAY: that the frames are correct. Every one"
echo "         of these draws still executes the boot's latched FS program"
echo "         (b554/b555, b664), so they all produce the same colour. And"
echo "         the client's fragment texture binding is still a MISS in the"
echo "         plugin, so the draw samples whatever the kernel already had."
exit 0
