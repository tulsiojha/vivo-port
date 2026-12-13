#!/bin/sh
#
# b671 -- WHICH PAGE DOES THE CLIENT'S QUAD'S FRAGMENT STAGE READ?
#
# WHY THIS BOOT EXISTS.
#
# b670 closed the geometry path: the client's quad retires 4/4 and writes
# 4096/4096, and its first dword is 0xff800000. Every reading of "the fragment
# stage runs one program for the whole boot" in this port has been an
# INFERENCE from that single dword -- b541 wrote this histogram precisely
# because `first` cannot tell a uniform box from a varied one, and then gated
# it on the first ten draws. The client's quad is draw ~242 (b656 `seq
# 242->244`, b670 `seq 246->248`), so the one draw that decides the wallpaper
# question has never had a histogram at all.
#
# Two facts from the b670 capture are what this boot is built on, and neither
# was in any earlier conclusion:
#
#   1. `b660 FS PAGE PRIMED at ring start -- prog 2 ... expect 40404040` wrote
#      fo2 into the FS page before the CP was pointed at the ring, and NO draw
#      in that boot produced 0x40404040.
#   2. A 64x64 surface draw at 16454 us DID produce `0xffbf8040 x4096` --
#      fo3's constant, uniformly, all six spatial samples. So a program this
#      port selects CAN reach the pipe; it is not a per-boot latch that
#      nothing can move.
#
# (2) is the one measured-positive program event in the port, and it came
# through op2_band_fs_own()'s private page + gOP2BandFsDecl, which the bind at
# :23864 honours for ANY submission. b671 offers that same mechanism to the
# client's quad, with a DIFFERENT program in each page so the dword says which
# one was read:
#
#   gOP2ShaderFsVirt  <- fo3  0xffbf8040   (what drawPrepare has always written)
#   gOP2BandFsVirt    <- fo2  0x40404040   (what the bind now NAMES)
#
# WHAT THE OUTCOMES MEAN
#
#   own_page    0x40404040  The SP read the page the bind NAMED. The address is
#                           the lever, and the client's draw can be given a
#                           program of our choosing. THIS IS THE UNLOCK: the
#                           next step is a real texture-mapping program there,
#                           not a second pipe or context.
#   page_a      0xffbf8040  The SP read the page drawPrepare() writes and the
#                           DECLARE decided nothing for this submission. Then
#                           the client's program IS controllable through
#                           drawPrepare alone and the fault is only in which
#                           index gets selected.
#   neither     0xff800000  The client's quad is bound by something neither
#                           call reaches. The fault is local to the client
#                           path, and the band's own draws are the control:
#                           they still produce fo3.
#
# A reading of 0xff800000 is NOT "the latch, as expected". It is the third
# outcome, and it is only meaningful beside the control's own histogram.
#
# Usage: tools/b671-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b671-verdict.sh <tag>}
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

M=$(grep -a 'b671: the client' "$L" | tail -1)
if [ -z "${M:-}" ]; then
    echo "    no 'b671:' line."
    echo
    echo "VERDICT: wrong_image -- the running kernel is not b671. Its client"
    echo "         quad still writes one program into one page and still gets"
    echo "         no histogram, so nothing below would be a reading of this"
    echo "         experiment. Rebuild and reflash before reading on."
    exit 19
fi
echo "    build:        b671 present"

ATT=$(grep -ac 'b652 CLIENT QUAD ->' "$L"); ATT=${ATT:-0}
RET=$(grep -a 'b652 CLIENT QUAD ->' "$L" | grep -ac 'fences 4/4'); RET=${RET:-0}
echo "    attempts:     $ATT ($RET retired 4/4)"

if [ "$ATT" -eq 0 ]; then
    echo
    echo "VERDICT: no_attempt -- the client-quad witness never fired, so no"
    echo "         submission carried either page. Check the b666 gate line and"
    echo "         the rep count before blaming the program."
    exit 20
fi

echo "    last attempt: $(grep -a 'b652 CLIENT QUAD ->' "$L" | tail -1 | sed 's/^.*F4b-2c: //')"

if [ "$RET" -eq 0 ]; then
    echo
    echo "VERDICT: no_retire -- the client's quad did not retire 4/4, so no"
    echo "         dword is a reading of any program. `ok 1` is the call's"
    echo "         return value; the fences are the pipe's answer."
    exit 21
fi

# The histograms this draw produced are the two lines of each kind nearest
# before its own CLIENT QUAD line -- the histogram prints inside drawInto,
# which the CLIENT QUAD line follows. Take the last of each kind in that
# window, and refuse if the window holds none: an absent histogram is the
# b671 gate failing, not a result.
LN=$(grep -an 'b652 CLIENT QUAD ->' "$L" | tail -1 | cut -d: -f1)
CUT=$((LN - 1))
SURF=$(head -n "$CUT" "$L" | grep -a 'surface histogram:' | tail -1)
CTL=$(head -n "$CUT" "$L" | grep -a 'control histogram:' | tail -1)

echo
echo "=== the client's quad's own box (b671's new gate) ==="
if [ -z "${SURF:-}" ]; then
    echo "    no 'surface histogram' before the CLIENT QUAD line."
    echo
    echo "VERDICT: no_histogram -- the b671 gate did not open for the client's"
    echo "         quad. gOP2ClientQuadW is set for exactly one drawSurface()"
    echo "         call, so an absent histogram means the latch was not set at"
    echo "         the moment drawInto ran -- check b668's retry path, which"
    echo "         clears it on failure."
    exit 22
fi
echo "    surface: $(printf '%s' "$SURF" | sed 's/^.*histogram: //')"
[ -n "${CTL:-}" ] && echo "    control: $(printf '%s' "$CTL" | sed 's/^.*histogram: //')"

# The count of the top bucket, not just the value: "0x40404040 x12" would be
# a partially-covered box, and calling that own_page would be the b541 defect
# (a distinct value read as a whole-box result).
DIST=$(printf '%s' "$SURF" | sed 's/.*histogram: \([0-9]*\) distinct.*/\1/')
TOP=$(printf '%s' "$SURF" | sed 's/.*-- \(0x[0-9a-f]*\) x\([0-9]*\).*/\1 \2/')
TOPV=$(printf '%s' "$TOP" | cut -d' ' -f1)
TOPC=$(printf '%s' "$TOP" | cut -d' ' -f2)
echo "    top value:    $TOPV in $TOPC dwords ($DIST distinct)"

echo
case "$TOPV" in
0x40404040)
    echo "VERDICT: own_page -- the client's quad ran fo2, the program in the"
    echo "         page its bind NAMED, and not fo3, the program drawPrepare()"
    echo "         wrote into the page the bind used to name. The fragment"
    echo "         stage's program is therefore selectable PER DRAW through"
    echo "         gOP2BandFsDecl."
    echo
    echo "         This is the unlock the port has been missing since b554."
    echo "         Wallpaper does not need a second pipe or context: it needs"
    echo "         a real texture-mapping program in that page. The next boot"
    echo "         should put kIr3FragCoordTex there with the client's own"
    echo "         surface as mip[0], and read the histogram for a RAMP."
    exit 0
    ;;
0xffbf8040)
    echo "VERDICT: page_a -- the client's quad ran fo3, the program in the"
    echo "         page drawPrepare() writes. The DECLARE of the band's page"
    echo "         decided nothing for this submission, so the client's program"
    echo "         is already controllable through the per-draw page write and"
    echo "         the remaining fault is only WHICH INDEX gets selected"
    echo "         (gOP2FsProg is reset to 2 by the per-arm sweep, b655)."
    exit 0
    ;;
0xff800000)
    echo "VERDICT: neither -- the client's quad ran neither of the two"
    echo "         programs this boot gave it: 0xff800000 is page C's texel"
    echo "         (0,0), i.e. a sampler, and neither page held one."
    echo
    echo "         So the client's submission is bound by something this boot"
    echo "         does not reach -- not the page drawPrepare writes and not"
    echo "         the address its bind names. Compare the control line above:"
    echo "         if the control also reads 0xff800000, both of this draw's"
    echo "         submissions are bound elsewhere and the fault is in the"
    echo "         client path, not in the pages."
    exit 0
    ;;
*)
    echo "VERDICT: unexpected -- the box's most common dword is $TOPV, which"
    echo "         is none of the three this boot predicts (0x40404040 for the"
    echo "         named page, 0xffbf8040 for drawPrepare's page, 0xff800000"
    echo "         for page C's texel). Read the full histogram above before"
    echo "         drawing any conclusion from it."
    exit 23
    ;;
esac
