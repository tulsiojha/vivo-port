#!/bin/sh
#
# b654 -- M6.1: does the fragment coordinate reach the shader?
#
# THE QUESTION, and why the last five boots could not answer it.
#
# Every draw in this project has been running fo1 (kIr3SamTex), because b554's
# DECLARE selected it at +load and the FS page is fetched once. fo1 is
# `mov r1.x, c0.x` -- it never reads r0, so its UV is a constant and every
# fragment samples texel (0,0). §7.197 proved that arithmetically: the `mul` by
# c0.z never executed. So b641-b643 were measuring fo1's output while reading it
# as fo4's.
#
# fo4 (kIr3FragCoordTex) is `mul r1.x, r0.x, c2.x` -- the only program in the
# table that reads the fragment coordinate, and therefore the only one that has
# never actually executed. b654 declares it, and completes fd3's third
# frag_coord register (GRAS_CL_CLIP_CNTL bits 23/24).
#
# THE DISCRIMINATOR IS ONE NUMBER: the histogram's distinct-dword count.
#
#   > 1 distinct   the coordinate is delivered -- B/G sweep with x and y
#   == 1 distinct  still one texel, so r0 is absent for a reason the coord
#                  mask does not reach
#
# Both halves are required for that number to mean anything: fo1 ignores r0, so
# the clip bits alone change nothing; fo4 without the coordinate still samples
# r0 = (1,1). That is why they shipped together and why this verdict refuses if
# either is missing from the capture.
#
# Usage: tools/b654-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b654-verdict.sh <tag>}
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
    # b654 -- SILENCE IS NOT PROOF THE CYCLE FINISHED.
    #
    # The port goes away and can come BACK, so the marker appears mid-stream.
    # b654's first verdict ran against an 882,118-byte prefix whose last line
    # was this marker; the finished capture is 1,142,562 bytes. That is
    # §7.198's prefix episode repeating, and the conclusion happened to hold
    # only because the extra 260 KB did not change the dword.
    #
    # cycle.sh writes `=== captured` exactly once, at the end. So a run log
    # that exists and does NOT carry it means the cycle is still running and
    # whatever is on disk is a prefix.
    if [ -f "out/$TAG-run.log" ] && ! grep -qa '=== captured ' "out/$TAG-run.log"; then
        echo "REFUSE: the cycle is STILL RUNNING (run log has no '=== captured')."
        echo "        On-disk $SZ bytes is a PREFIX, not the capture. SILENCE can"
        echo "        appear mid-stream because the port can come back."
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

# ------------------------------------------- 1. did the KERNEL half land
#
# The clip value is printed by the stream that carries it. A grep of the binary
# is not a measurement of the ring, so this line is the proof that the change
# reached the hardware and not just the source tree.
CLIP=$(grep -a 'b654 GRAS_CL_CLIP_CNTL' "$L" | tail -1)
echo
echo "=== kernel half: the clip value the stream carried ==="
if [ -z "${CLIP:-}" ]; then
    echo "    NO b654 CLIP LINE. The kernel half is not in this image, so the"
    echo "    coordinate question was not asked. Check the boot image first."
    exit 7
fi
echo "    $(printf '%s' "$CLIP" | sed 's/^.*F4b-2d: //')"
case "${CLIP}" in
    *0x01bb0000*) echo "    PASS -- bits 23/24 set, fd3's coord set is complete." ;;
    *) echo "    !! the stream carried something else -- read the line above." ;;
esac

# ------------------------------------------- 2. did the PLUGIN half land
#
# The DECLARE is the only place the program is chosen before the first draw, so
# `prog 4` is the positive evidence that the system flash put the new bundle on
# the device. `prog 1` means the old bundle is still there and NOTHING else in
# this capture is evidence about fo4.
DECL=$(grep -a 'b554 DECLARE' "$L" | tail -1)
echo
echo "=== plugin half: which program the declare selected ==="
if [ -z "${DECL:-}" ]; then
    echo "    NO DECLARE LINE -- the plugin did not declare at +load."
    exit 8
fi
echo "    $(printf '%s' "$DECL" | sed 's/^.*F4b-2a: //')"
DPROG=$(printf '%s' "$DECL" | sed -n 's/.*-> prog \([0-9]*\),.*/\1/p')
if [ "${DPROG:-}" != "4" ]; then
    echo
    echo "VERDICT: THE OLD BUNDLE IS STILL ON THE DEVICE (prog ${DPROG:-?}, want 4)."
    echo "         The system flash did not land, so fo4 never ran and this"
    echo "         boot says nothing about the coordinate. Re-flash the system"
    echo "         image before reading anything below."
    exit 9
fi
echo "    PASS -- prog 4 = ca_uber_fragment_lp0_cp0_fo4 (kIr3FragCoordTex)."

# ------------------------------------------- 3. THE DISCRIMINATOR
HIST=$(grep -a 'histogram:' "$L" | grep -a 'band\|control' | tail -1)
[ -n "${HIST:-}" ] || HIST=$(grep -a 'histogram:' "$L" | tail -1)
echo
echo "=== the discriminator: distinct dwords in the painted region ==="
if [ -z "${HIST:-}" ]; then
    echo "VERDICT: NO HISTOGRAM. Nothing painted, so there is no texel to"
    echo "         count. That is a draw problem, not a coordinate one."
    exit 10
fi
echo "    $(printf '%s' "$HIST" | sed 's/^.*histogram: //')"

# The count is the FIRST token after `histogram: `, so the prefix has to be
# stripped before anchoring. b654's first run anchored at the start of the
# whole log line, matched nothing, and the empty result was defaulted to 0 --
# which printed `distinct: 0` and produced the right conclusion for the wrong
# reason. A parse that fails must REFUSE, not fall back to a plausible number:
# that is the saturated-`nz` defect in a different instrument.
DIST=$(printf '%s' "$HIST" | sed 's/^.*histogram: //' | sed -n 's/^\([0-9][0-9]*\) distinct.*/\1/p')
if [ -z "${DIST:-}" ]; then
    echo
    echo "VERDICT: COULD NOT PARSE THE DISTINCT COUNT. The histogram line is"
    echo "         present but its first token is not a number, so there is no"
    echo "         reading here -- do not infer one from the dword list."
    exit 17
fi
echo "    distinct: $DIST   (1 = one texel; >1 = the coordinate is delivered)"

# THE DWORD IS THE CRITERION, NOT THE COUNT.
#
# kIr3FragCoordTex's own source states the three outcomes, one dword apart:
#
#   0xff800330  r0 = (1,1)          -> u 0.75, v 1.0 -> tx 48 ty 3
#   0xff80033f  r0 = the coordinate -> clamps to edge -> tx 63 ty 3
#   0xff800000  the MOV program ran -> u,v = c0.xy = (1/1242, 1/512) -> (0,0)
#
# So (0,0) does NOT mean "fo4 ran and the coordinate is zero". It means the
# program that executed ignores r0 entirely -- which is fo1. And a distinct
# count of 1 is consistent with all three, which is why the count alone cannot
# decide this and b654's first verdict read it as "fo4 ran".
#
# This is §7.197's b635 defect in a new place: the `BAND ... prog fo4` line is
# a lookup in kOp2FsProgs[gOP2FsProg], and gOP2FsProg is what the DECLARE set.
# It reports the SELECTION, never the execution.
D0=$(printf '%s' "$HIST" | sed 's/^.*histogram: //' | sed -n 's/.*-- \(0x[0-9a-fA-F]*\) x.*/\1/p')
echo "    first dword: ${D0:-?}"

if [ "$DIST" -gt 1 ]; then
    echo
    echo "VERDICT: THE FRAGMENT COORDINATE IS DELIVERED. $DIST distinct dwords"
    echo "         in the painted region means the UV moves with the fragment"
    echo "         position -- the first time in this project that a program"
    echo "         reading r0 has produced more than one value."
    echo
    echo "         M6.1's varying plumbing now has a foundation. The next"
    echo "         question is whether the ramp matches 1/1242 in x."
    exit 0
fi

case "${D0:-}" in
    0xff800330)
        echo
        echo "VERDICT: fo4 EXECUTES, AND r0 = (1,1). The multiplier ran"
        echo "         (u 0.75, v 1.0 -> texel 48,3) but the coordinate is a"
        echo "         constant, so the UV is not the fragment position. The"
        echo "         program lever WORKS from the declare; what is missing is"
        echo "         the coordinate itself -- the vertex-stage varying."
        exit 0 ;;
    0xff80033f)
        echo
        echo "VERDICT: fo4 EXECUTES AND r0 IS THE FRAGMENT COORDINATE, clamped"
        echo "         to the edge (texel 63,3). The coordinate is delivered."
        echo "         M6.1 is unblocked: the UV is real, and the next step is"
        echo "         the 1/1242 scale rather than the plumbing."
        exit 0 ;;
    0xff800000)
        echo
        echo "VERDICT: fo4 DID NOT EXECUTE. (0,0) is the branch that means the"
        echo "         MOV program ran -- fo1 -- because fo1's UV is the constant"
        echo "         c0.xy = (1/1242, 1/512), which lands on texel (0,0)."
        echo
        echo "         The DECLARE did set gOP2FsProg to 4, and the 'BAND ... prog"
        echo "         fo4' line reports that selection -- but that line is a"
        echo "         TABLE LOOKUP, not a measurement of what the pipe fetched."
        echo "         §7.197 caught the same defect in b635 (program_absent)."
        echo
        echo "         So the program lever is now closed from a FOURTH direction:"
        echo "           b643  new bytes at the same address        -> (0,0)"
        echo "           b644  new bytes at a new, declared address -> (0,0)"
        echo "           b645  address inside the draw's own stream -> (0,0)"
        echo "           b646  CP_LOAD_STATE of program + constants -> (0,0)"
        echo "           b654  the DECLARE selecting a different entry -> (0,0)"
        echo "         Five independent levers, one outcome. The FS executes fo1"
        echo "         and no kernel-side selection reaches the pipe. This is a"
        echo "         real answer, and it is the strongest evidence yet that the"
        echo "         program is taken before any of our code runs."
        exit 12 ;;
    *)
        echo
        echo "VERDICT: UNRECOGNISED DWORD ${D0:-?}. Not one of the three the"
        echo "         program documents, so read the histogram line by hand"
        echo "         before drawing any conclusion from it."
        exit 13 ;;
esac
