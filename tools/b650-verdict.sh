#!/bin/sh
#
# b650 -- M6.3: does the client's geometry survive the trip to the kernel?
#
# This boot draws NOTHING. It carries 4 vertices and 6 indices from the plugin
# to the kernel and has the kernel log what arrived, so the verdict is about
# BYTES, not about a colour. A flat panel here is expected and is not a
# failure signal -- reading it as one would be the b648 mistake in reverse.
#
# The pass condition is POSITIVE and paired, because either half alone is
# ambiguous:
#
#   the plugin line  `b650 QUAD -> kr 0x0 ok 1 vGot 256 iGot 12`   what was sent
#   the kernel lines `b650 QUAD v0 .. v3`, `b650 QUAD indices ...`  what arrived
#
# A plugin line with vGot 0 means the kernel dropped it; kernel lines without a
# plugin line mean the plugin never sent. Both are failures, and they are
# different failures -- which is the whole reason the readback exists.
#
# Usage: tools/b650-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b650-verdict.sh <tag>}
L="out/$TAG-cycle.log"
O="out/$TAG-cycle.out"

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }

SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

# ---------------------------------------------------------------- preconditions
#
# Two legitimate closures: cycle.sh's `=== captured N bytes`, or the capture
# tool's own SILENCE marker (this device goes silent with no panic -- a standing
# OPEN item -- so the second case is normal here). A file that stops mid-line
# with neither is a killed runner and its tail cannot be trusted.
LAST=$(grep -av '^[[:space:]]*$' "$L" | tail -1)
if grep -qa '=== captured ' "$O" 2>/dev/null; then
    CLOSED=$(grep -a '=== captured ' "$O" | tail -1 | sed 's/.*captured \([0-9]*\) bytes.*/\1/')
    [ "$CLOSED" = "$SZ" ] || {
        echo "REFUSE: closed size $CLOSED != on-disk $SZ"; exit 3; }
    echo "closed:  yes (=== captured, size agrees)"
elif printf '%s' "$LAST" | grep -q 'SILENCE: the port went away'; then
    echo "closed:  yes (capture tool's SILENCE marker -- its own last write)"
else
    echo "REFUSE: capture not closed -- no '=== captured' and no SILENCE marker"
    echo "        last line: $(printf '%s' "$LAST" | cut -c1-70)"
    exit 3
fi

# `OP2 PANIC: "hard boot cap N s reached"` fires on EVERY capped boot, so
# counting it as a panic makes a green boot and a crash read alike.
PANIC=$(grep -a 'OP2 PANIC' "$L" | grep -avc 'hard boot cap'); PANIC=${PANIC:-0}
CAPS=$(grep -ac 'hard boot cap' "$L"); CAPS=${CAPS:-0}
echo "health:  panic(non-cap) $PANIC   cap resets $CAPS"
[ "$PANIC" -eq 0 ] || { echo "REFUSE: a real panic -- read it before this verdict"; exit 5; }

# The b648 defect, kept as a standing gate: a probe that kills its subject
# measures nothing, and the symptom is identical to a client that declined.
NSEL=$(grep -ac 'unrecognized selector' "$L"); NSEL=${NSEL:-0}
echo "objc:    unrecognized selector x$NSEL"
[ "$NSEL" -eq 0 ] || {
    echo "VERDICT: FAIL -- a probe is still killing the client."
    grep -a 'unrecognized selector' "$L" | sed 's/^.*|backboardd| *//' |
        sort | uniq -c | head -4
    exit 6; }

# ---------------------------------------------------------------- 1. the wire
SENT=$(grep -a 'b650 QUAD ->' "$L" | tail -1)
NSENT=$(grep -ac 'b650 QUAD ->' "$L"); NSENT=${NSENT:-0}
echo "plugin:  b650 QUAD -> x$NSENT"
if [ "$NSENT" -eq 0 ]; then
    echo
    echo "VERDICT: the plugin never submitted. Read the reason it gave --"
    echo "         op2_submit_quad refuses by name and the two refusals mean"
    echo "         different things:"
    grep -a 'b650 QUAD -- NOT SENT' "$L" | sed 's/^.*OP2 METAL: //' | head -3
    echo "         'vb none'   = the client bound nothing at index 0"
    echo "         'stride 0'  = no pipeline came through the overridden method,"
    echo "                       which would implicate b649's recording"
    echo "         If NEITHER line is present the new plugin is not on the device."
    exit 7
fi
echo "         $(printf '%s' "$SENT" | sed 's/^.*OP2 METAL: //')"

VGET=$(printf '%s' "$SENT" | sed -n 's/.*vGot \([0-9]*\).*/\1/p')
IGET=$(printf '%s' "$SENT" | sed -n 's/.*iGot \([0-9]*\).*/\1/p')
VGET=${VGET:-0}; IGET=${IGET:-0}
echo "readback: vGot $VGET  iGot $IGET  (the kernel's own count)"
if [ "$VGET" -eq 0 ]; then
    echo
    echo "VERDICT: SENT BUT NOT RECEIVED. The plugin says it submitted and the"
    echo "         kernel reports 0 bytes. That is the wire, not the geometry --"
    echo "         check that both sides agree on the struct (field-for-field)."
    exit 8
fi

# --------------------------------------------------------- 2. what arrived
NV=$(grep -ac 'b650 QUAD v[0-9]' "$L"); NV=${NV:-0}
NIX=$(grep -ac 'b650 QUAD indices' "$L"); NIX=${NIX:-0}
echo "kernel:  vertex lines $NV   index lines $NIX"
if [ "$NIX" -eq 0 ]; then
    echo
    echo "VERDICT: the vertex payload arrived but the index line did not. Read"
    echo "         the QUAD line above: iBytes 0 means the index buffer was"
    echo "         bound at an offset past its storage."
    exit 9
fi

echo
echo "=== the vertices, as the client wrote them (raw dwords, hex) ==="
grep -a 'b650 QUAD v[0-9]' "$L" | sed 's/^.*OP2 KMD: //'
echo
echo "=== the indices ==="
grep -a 'b650 QUAD indices' "$L" | sed 's/^.*OP2 KMD: //' | head -2

# The stride the kernel was told, so the decode below is anchored to a measured
# number rather than to the one this script assumes.
STRIDE=$(printf '%s' "$SENT" | sed -n 's/.*stride \([0-9]*\).*/\1/p'); STRIDE=${STRIDE:-0}
echo
echo "=== decode, anchored to the stride the plugin sent ($STRIDE) ==="
echo "    attr0 fmt 31 (float4) at offset 0  -> x y z w"
echo "    attr1 fmt 29 (float2) at offset 16"
echo "    attr2 fmt 29 (float2) at offset 24"
echo "    attr3 fmt 29 (float2) at offset 32"

echo
echo "VERDICT: LANDED. The client's geometry crossed the user/kernel line and"
echo "         the kernel read it back. This boot draws nothing by design, so"
echo "         the panel says nothing about it either way."
exit 0
