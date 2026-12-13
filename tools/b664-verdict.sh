#!/bin/sh
#
# b664 -- DID THE GDSC COLLAPSE ACTUALLY RESET THE BLOCK?
#
# WHY THIS BOOT EXISTS.
#
# b663 measured `GDSCR 0xa0222000 -> 0x68222001 -> 0xa0222000` and concluded
# that a re-init does not reload the SP's program. That conclusion rests on a
# reading that is not the one it needs: GDSC_PWR_ON dropping is the power
# REQUEST being acknowledged, and a retention state -- rail held, registers
# kept -- produces the same two transitions and the same register values. The
# restore returned GDSCR to exactly what it was before, which is equally
# consistent with "the state never left". So b663's result is provisional
# until something proves the state actually went away.
#
# THE THREE-PART MEASUREMENT (see reinitProbe() in OP2GPU8916.cpp):
#
#   A  write 0xa5a5c3c3 to CP_SCRATCH_REG0, read it back
#   B  collapse, restore, read it again
#   C  write a DIFFERENT pattern, read it back
#
# A and C together license B. B alone cannot: "reads 0 after restore" is also
# what a dead block returns, so a cleared register proves nothing until C
# shows the block is writable again. That is the "tell absent from never got
# there" rule, and it is why this boot has three writes and not one.
#
# WHAT EACH OUTCOME MEANS
#
#   real_reset   B cleared, C alive -> the domain really went down, so b663
#                stands: a power cycle does NOT reload the SP's program, and
#                b555's list is down to "a second pipe or context".
#   retention    B survived -> the collapse was cosmetic. b663 is VOID and has
#                to be redone before anything is built on it.
#   void_*       the instrument failed, not the hypothesis. Refuse to read.
#
# Usage: tools/b664-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b664-verdict.sh <tag>}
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
    if [ -f "out/$TAG-run.log" ] && ! grep -qa '=== captured ' "out/$TAG-run.log"; then
        echo "REFUSE: the cycle is STILL RUNNING (run log has no '=== captured')."
        echo "        On-disk $SZ bytes is a PREFIX, not the capture."
        exit 4
    fi
    echo "closed:  yes (SILENCE marker, and the run log closed)"
else
    echo "REFUSE: capture not closed -- no '=== captured' and no SILENCE marker"
    echo "        last line: $(printf '%s' "$LAST" | cut -c1-70)"
    exit 3
fi

PANIC=$(grep -a 'OP2 PANIC' "$L" | grep -avc 'hard boot cap'); PANIC=${PANIC:-0}
CAPS=$(grep -ac 'hard boot cap' "$L"); CAPS=${CAPS:-0}
echo "health:  panic(non-cap) $PANIC   cap resets $CAPS"

# A PANIC IS CLASSIFIED BY POSITION, NOT BLANKET-REFUSED.
#
# This boot panics with `vm_purgeable.c:1581 purgeable_nonvolatile_count > 0`
# AFTER SpringBoard takes a USER_BREAKPOINT and exits. b663 carried the same
# panic twice, so it is pre-existing and not caused by this probe. What
# matters is only whether the probe COMPLETED before the panic: a panic that
# lands between A and C would leave a half-written triple and every reading
# from it would be a prefix. So the refusal is positional.
FIRSTPANIC=$(grep -an 'OP2 PANIC' "$L" | grep -av 'hard boot cap' | head -1 | cut -d: -f1)
FIRSTC=$(grep -an 'b664 RESET-PROOF C --' "$L" | head -1 | cut -d: -f1)
if [ "$PANIC" -gt 0 ]; then
    if [ -z "${FIRSTC:-}" ] || { [ -n "${FIRSTPANIC:-}" ] && [ "$FIRSTPANIC" -lt "$FIRSTC" ]; }; then
        echo "REFUSE: a panic at line ${FIRSTPANIC:-?} lands BEFORE the probe's"
        echo "        C read (${FIRSTC:-never}), so the triple is incomplete."
        echo "        Nothing here can be read as a reset measurement."
        exit 5
    fi
    echo "         (pre-existing, line $FIRSTPANIC, AFTER the probe's C read at"
    echo "          $FIRSTC -- b663 carried the same panic twice. Noted, not"
    echo "          treated as invalidating: the triple completed first.)"
fi

NSEL=$(grep -ac 'unrecognized selector' "$L"); NSEL=${NSEL:-0}
echo "objc:    unrecognized selector x$NSEL"
[ "$NSEL" -eq 0 ] || { echo "VERDICT: void_client -- a probe is still killing the client."; exit 6; }

echo
echo "=== the facts, measured from the log ==="

# The ring is circular and boot 2 replays it, so the same block can appear
# more than once. The LAST one is the freshest attempt in this capture.
A=$(grep -a 'b664 RESET-PROOF A --' "$L" | tail -1)
B=$(grep -a 'b664 RESET-PROOF B --' "$L" | tail -1)
C=$(grep -a 'b664 RESET-PROOF C --' "$L" | tail -1)
R=$(grep -a 'b663 REINIT -- the domain REFUSED' "$L" | tail -1)

if [ -z "${A:-}" ]; then
    echo "    no 'b664 RESET-PROOF A' line at all."
    echo
    echo "VERDICT: no_probe -- the probe never ran. Either reinitProbe() was"
    echo "         not reached (the band gate did not fire) or the binary on"
    echo "         the device is not this build. Neither is a GPU result."
    exit 20
fi
echo "    A: $(printf '%s' "$A" | sed 's/^.*b664 RESET-PROOF A -- //')"

ALAND=$(printf '%s' "$A" | grep -c 'read back.*landed')
if [ "$ALAND" -eq 0 ]; then
    echo
    echo "VERDICT: void_instrument -- CP_SCRATCH_REG0 did not take the write,"
    echo "         so the register is not R/W from the CPU and nothing below"
    echo "         it can be read. This is a broken instrument, NOT evidence"
    echo "         that the domain survived."
    exit 21
fi

if [ -z "${B:-}" ] || [ -z "${C:-}" ]; then
    echo "    B/C: absent"
    if [ -n "${R:-}" ]; then
        echo "    refused: $(printf '%s' "$R" | sed 's/^.*REINIT -- //' | cut -c1-100)"
    fi
    echo
    echo "VERDICT: void_no_collapse -- A landed but there is no B/C pair, so"
    echo "         the collapse never completed. The block was not idle (that"
    echo "         is the usual reason) and the domain was left alone. A"
    echo "         refused collapse is a null result and must be reported as"
    echo "         one, not read as 'the latch survived'."
    exit 22
fi

echo "    B: $(printf '%s' "$B" | sed 's/^.*b664 RESET-PROOF B -- //')"
echo "    C: $(printf '%s' "$C" | sed 's/^.*b664 RESET-PROOF C -- //')"

BVAL=$(printf '%s' "$B" | sed -n 's/.*restore = \(0x[0-9a-fA-F]*\).*/\1/p')
CSURV=$(printf '%s' "$B" | grep -c 'SURVIVED')
CALIVE=$(printf '%s' "$C" | grep -c 'block is alive')
if [ -z "${BVAL:-}" ]; then
    echo
    echo "VERDICT: void_parse -- could not read B's value. Refusing to default"
    echo "         to a number: that is how b654 printed the right answer for"
    echo "         the wrong reason."
    exit 23
fi

# ------------------------------------------------------- the reading
#
# Post-reinit corroboration: with fo3 forced, the draws that follow are the
# program half of the same boot. Counted, not interpreted -- the verdict is
# about the reset, and this only says whether b663's program reading repeated.
#
# The window starts at the FIRST `REINIT -- DONE` that follows the first
# completed C read, not at the last one in the file: the ring can hold two
# boots' worth of probe blocks, and anchoring on the last one counts zero
# draws while looking like a result.
AFTER=$(awk -v s="${FIRSTC:-0}" '/b663 REINIT -- DONE/ && NR>s {print NR; exit}' "$L")
AFTER=${AFTER:-0}
if [ "$AFTER" -gt 0 ]; then
    N_TELL=$(awk -v s="$AFTER" 'NR>s && /first 0xffbf8040/' "$L" | wc -l | tr -d ' ')
    N_MARK=$(awk -v s="$AFTER" 'NR>s && /first 0xff800000|first 0xff800332/' "$L" | wc -l | tr -d ' ')
else
    N_TELL=0; N_MARK=0
fi
echo "    post-reinit window: from line $AFTER"
echo "    post-reinit draws: fo3 constant $N_TELL, page-C marker $N_MARK"

if [ "$CALIVE" -eq 0 ]; then
    echo
    echo "VERDICT: void_block_dead -- the domain did not come back writable,"
    echo "         so B's value cannot be told from a dead block returning 0."
    echo "         b663's program reading stays UNPROVEN; fix the restore"
    echo "         before drawing any conclusion from a cleared register."
    exit 24
fi

if [ "$CSURV" -gt 0 ]; then
    echo
    echo "VERDICT: retention -- CP_SCRATCH_REG0 still held A's pattern after"
    echo "         the collapse/restore (B read $BVAL, expected it to clear)."
    echo "         The block kept its state across a collapse that was"
    echo "         acknowledged, so the 'collapse' was cosmetic."
    echo
    echo "         CONSEQUENCE: b663 is VOID. 'A re-init does not reload the"
    echo "         SP's program' was measured on a domain that never went down,"
    echo "         so it measured nothing. b555's list is back to BOTH"
    echo "         candidates -- a second pipe or context, AND a re-init."
    echo "         Do not build on b663 until a real power-down is achieved."
    exit 0
fi

echo
echo "VERDICT: real_reset -- CP_SCRATCH_REG0 cleared across the collapse"
echo "         (B read $BVAL, not A's 0xa5a5c3c3) and took a new pattern"
echo "         afterwards, so the state really left and the block came back"
echo "         writable. The reset is proven, not acknowledged."
echo
echo "         CONSEQUENCE: b663 STANDS. A power cycle of the oxili domain"
echo "         does NOT reload the SP's instruction buffer -- $N_MARK draws"
echo "         still read page C's marker with fo3 forced."
echo
echo "         THE $N_TELL '0xffbf8040' LINES ARE NOT COUNTED AS fo3. That"
echo "         dword also appears in b663 at line 5085, BEFORE anything"
echo "         forced prog 3, with changed 4096/4096 -- so it is the band's"
echo "         own output and not an exclusive signature of kIr3FsTelltale."
echo "         b655's discriminator is ambiguous for this reason; do not"
echo "         read those lines as 'fo3 executed'."
echo
echo "         Of b555's two candidates only 'a second pipe or context' is"
echo "         left, or the program is read from a source never pointed at."
exit 0
