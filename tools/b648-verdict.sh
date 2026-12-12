#!/bin/sh
#
# b648 -- M6.3, the pipeline's vertex layout. RECORD-ONLY boot: this run must
# produce no new draw, so the verdict is "what did the client's pipeline say",
# not a colour.
#
# Usage: tools/b648-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b648-verdict.sh <tag>}
L="out/$TAG-cycle.log"
O="out/$TAG-cycle.out"

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }

SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

if ! grep -qa '=== captured ' "$O" 2>/dev/null; then
    echo "REFUSE: capture not closed -- no '=== captured' line in $O"
    exit 3
fi
CLOSED=$(grep -a '=== captured ' "$O" | tail -1 | sed 's/.*captured \([0-9]*\) bytes.*/\1/')
[ "$CLOSED" = "$SZ" ] || {
    echo "REFUSE: closed size $CLOSED != on-disk $SZ"; exit 3; }
echo "closed:  yes"

# The marker is printed at class-install time, so its absence means the plugin
# did not load -- not that the client built no pipeline. Those are different.
MK=$(grep -ac 'b648 M6.3n PIPE --' "$L"); MK=${MK:-0}
echo "marker:  b648 M6.3n PIPE -- x$MK"
if [ "$MK" -eq 0 ]; then
    echo "REFUSE: the b648 plugin did not load -- this capture cannot say"
    echo "        anything about the client's pipeline. Check that the"
    echo "        system partition actually carries the new bundle."
    exit 4
fi

PANIC=$(grep -a 'OP2 PANIC' "$L" | grep -avc 'hard boot cap'); PANIC=${PANIC:-0}
CAPS=$(grep -ac 'hard boot cap' "$L"); CAPS=${CAPS:-0}
echo "health:  panic(non-cap) $PANIC   cap resets $CAPS"
[ "$PANIC" -eq 0 ] || { echo "REFUSE: a real panic"; exit 5; }

# ---------------------------------------------------------------- the reading
NP=$(grep -ac 'PIPE [0-9]* vstride\|PIPE [0-9]* NO vertexDescriptor' "$L")
NP=${NP:-0}
echo "pipelines recorded: $NP"
if [ "$NP" -eq 0 ]; then
    echo "VERDICT: no pipeline was built through the overridden method."
    echo "         Either the client builds none, or it uses a different"
    echo "         spelling than newRenderPipelineStateWithDescriptor:error:."
    echo "         Do NOT read this as 'the descriptor is unavailable'."
    grep -a 'newRenderPipelineStateWithDescriptor' "$L" | head -4
    exit 6
fi

echo
echo "=== the descriptor, as the client stated it ==="
grep -a 'PIPE [0-9]* vstride\|PIPE [0-9]* NO vertexDescriptor\|PIPE layout\|PIPE attr' "$L" |
    sed 's/^.*OP2 METAL: //' | head -40

echo
echo "=== the draw it belongs to ==="
grep -a 'DRAW indexed' "$L" | sed 's/^.*OP2 METAL: //' | head -4

echo
echo "VERDICT: recorded. This boot changes no GPU state by design --"
echo "         the numbers above are the input to the repack in b649."
exit 0
