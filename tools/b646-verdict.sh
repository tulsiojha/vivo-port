#!/bin/sh
#
# b646 -- THE THREE-WAY CRITERION, APPLIED MECHANICALLY.
#
# The point of this script is not convenience. b646's criterion is "which
# dword the band paints", and a criterion applied by hand is one that drifts:
# b644's verdict was first computed on a 77% prefix of its capture and
# reported 8 rows where the whole log had 56. So this refuses to print a
# verdict unless the capture is CLOSED, the image is the right one, and every
# precondition the reading rests on is a line in the log.
#
# Usage: tools/b646-verdict.sh <tag>
#        reads out/<tag>-cycle.log and out/<tag>-cycle.out
#
set -u

TAG=${1:?usage: b646-verdict.sh <tag>}
L="out/$TAG-cycle.log"
O="out/$TAG-cycle.out"

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }

SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

# ---------------------------------------------------------------- closed?
# cycle.sh prints "=== captured N bytes -> PATH ===" only after the reader
# has exited. Without it the log may still be growing, and a verdict on a
# prefix cannot tell "nothing changed later" from "it changed later".
if ! grep -qa '=== captured ' "$O" 2>/dev/null; then
    echo "REFUSE: capture not closed -- $O has no '=== captured' line."
    echo "        (b644's first verdict was computed on a 77% prefix.)"
    exit 3
fi
CLOSED=$(grep -a '=== captured ' "$O" | tail -1 | sed 's/.*captured \([0-9]*\) bytes.*/\1/')
if [ "$CLOSED" != "$SZ" ]; then
    echo "REFUSE: closed size $CLOSED != on-disk size $SZ -- the file moved."
    exit 3
fi
echo "closed:  yes ($CLOSED bytes)"

# ------------------------------------------------------------- right image?
# The b646 marker is unconditional and carries a word (OWNLOAD) that appears
# nowhere else, so its absence means the wrong image, not a quiet boot.
MK=$(grep -ac 'b646 M6.3l OWNLOAD --' "$L")
echo "marker:  b646 M6.3l OWNLOAD -- x$MK"
if [ "$MK" -eq 0 ]; then
    echo "REFUSE: wrong image -- the b646 marker is not in this capture."
    exit 4
fi

# ---------------------------------------------------------------- health?
PANIC=$(grep -a 'OP2 PANIC' "$L" | grep -avc 'hard boot cap')
PANIC=${PANIC:-0}
CAPS=$(grep -ac 'hard boot cap' "$L"); CAPS=${CAPS:-0}
echo "health:  panic(non-cap) $PANIC   cap resets $CAPS"
if [ "$PANIC" -ne 0 ]; then
    echo "REFUSE: a real panic -- this boot measured a crash, not a draw."
    grep -a 'OP2 PANIC' "$L" | grep -av 'hard boot cap' | head -3
    exit 5
fi

# ------------------------------------------- did the band draw, with OUR payload?
# The witness prints once, from inside the band's gate. If it is absent the
# band never drew and the distinct-dword set would be measuring nothing --
# which is "never got there", not "absent".
W=$(grep -a 'OWNLOAD prog' "$L" | head -1)
if [ -z "$W" ]; then
    echo "REFUSE: the band never drew -- no OWNLOAD witness. The FB rows, if"
    echo "        any, are some other draw's."
    exit 6
fi
echo "witness: $W"
case "$W" in
    *'0x10120000 0x40c00004'*) PAYLOAD=ok ;;
    *) PAYLOAD=bad ;;
esac
echo "payload: $PAYLOAD (want 0x10120000 0x40c00004 = mul by c0.z/c0.w)"

# -------------------------------------------------- is this the band's stream?
# NOT `grep 'b637 RBRC'`: there is a DECOY line, `b637 RBRCOTHER ... -- NOT the
# band (bin 38 w 1242)`, whose parenthetical contains "w 1242" and which
# therefore matched the first version of this check. It verified a line that
# says in words it is not the band -- the b575 trap (a regex that cannot see
# the distinction attributes one line's meaning to another). The real line is
# `b637 RBRC 0x... bin 38 coord N w 1242`, so match the space and the bin.
RBRC=$(grep -a 'b637 RBRC 0x' "$L" | grep -a 'bin 38' | grep -a 'w 1242' | head -1)
if [ -z "$RBRC" ]; then
    echo "REFUSE: no band RBRC (bin 38, w 1242) -- cannot prove the stream"
    echo "        under test is the band's. RBRCOTHER does not count."
    exit 7
fi
case "$RBRC" in
    *'coord 15'*) echo "stream:  $RBRC" ;;
    *) echo "REFUSE: band RBRC present but COORD_MASK is not complete:"
       echo "        $RBRC"
       exit 7 ;;
esac

# The extra packets must not have broken the tail: b503 lost its fences to a
# shorter stream and the boot measured nothing about either packet.
FB4=$(grep -ac 'fences 4/4' "$L")
echo "fences:  4/4 on $FB4 submissions"
if [ "$FB4" -eq 0 ]; then
    echo "REFUSE: no submission retired 4/4 -- the stream lost its tail."
    exit 8
fi

# ------------------------------------------------------------- the reading
# The readback prints ONE LINE PER (row, pass). Counting lines and calling them
# "rows" overstates the population: b646's 56 lines are 8 row indices at stride
# 64, read 7 times. Report all three numbers, because "56 rows" and "8 rows,
# 7 times" are different claims about the same bytes.
LINES=$(grep -ac 'OP2 FB: b590 row' "$L")
IDX=$(grep -a 'OP2 FB: b590 row' "$L" | sed 's/.*b590 row \([0-9]*\).*/\1/' | sort -n -u | tr '\n' ' ')
NIDX=$(echo "$IDX" | wc -w | tr -d ' ')
echo "lines:   $LINES"
echo "row idx: $NIDX distinct -> $IDX"
if [ "$NIDX" -lt 4 ]; then
    echo "REFUSE: only $NIDX distinct row indices -- not a band readback."
    exit 9
fi
PASSES=$(awk "BEGIN{printf \"%d\", $LINES/$NIDX}")
echo "passes:  $PASSES"

SET=$(grep -a 'OP2 FB: b590 row' "$L" |
    sed 's/.*left \(0x[0-9a-f]*\) mid \(0x[0-9a-f]*\) right \(0x[0-9a-f]*\).*/\1 \2 \3/' |
    tr ' ' '\n' | sort -u | tr '\n' ' ')
ND=$(echo "$SET" | wc -w | tr -d ' ')
N=$(awk "BEGIN{print $LINES*3}")
echo "samples: $N ($LINES lines x 3 columns)"
echo "distinct dwords ($ND): $SET"

if [ "$PAYLOAD" != "ok" ]; then
    echo "VERDICT: refuse -- the load did not carry the program under test."
    exit 10
fi

# ------------------------------------------------------------------ verdict
case "$ND:$SET" in
"1:0xff800330 ")
    echo "VERDICT: (48,3) -- THE STORE IS THE SOURCE AND IT RELOADS."
    echo "         The operand executed with r0 = (1,1). M6.3 unblocks."
    RC=0 ;;
"1:0xff800000 ")
    echo "VERDICT: (0,0) -- THE STORE IS LATCHED BEFORE THE DRAW."
    echo "         The load is in the band's stream and changes nothing, so"
    echo "         M6.3's per-draw model is wrong: the only lever left is the"
    echo "         init path, not the draw."
    RC=11 ;;
*)
    # A colour is the third outcome and the one no address experiment could
    # produce: it means the load WORKS and carried somebody else's program.
    COLOUR=no
    for d in $SET; do
        case "$d" in
        0x3f*|0x7f*|0x40*|0x80*|0xbf*) COLOUR=maybe ;;
        esac
    done
    echo "VERDICT: neither (48,3) nor (0,0) -- $ND distinct dwords."
    echo "         colour-shaped dword present: $COLOUR"
    echo "         If a colour: the load takes effect and the payload was not"
    echo "         ours (the bind's kIr3FsPad2XY won) -- the mechanism is"
    echo "         right and the ordering inside the stream is wrong."
    RC=12 ;;
esac

echo
echo "Read the criterion the DRIVER printed, not the runner's narrative:"
echo "  the three outcomes are named in the b646 M6.3l OWNLOAD marker."
exit $RC
