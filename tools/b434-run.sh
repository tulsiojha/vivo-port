# b434: THE SECOND SUBMISSION -- can the ring be reused inside one boot?
#
# Twelve of twelve drawing stages are measured. Every one of them was produced
# by a single submission that ran once, at boot, and then the boot ended. That
# is the structural reason nothing has ever moved on this panel: not a missing
# primitive, but the fact that the driver has only ever submitted once.
#
# b434 submits twice. The second submission is queued behind the first at the
# current WPTR -- no rewind -- and it draws the same twelve blocks 80 rows
# lower, so its pixels are its own and its delta is attributable.
#
# THE ORDER IS THE EXPERIMENT. The first draw's count, box, probes and samples
# are all printed before the second submission is attempted. b328, b339 and
# b367 each wedged on a second submission and each wedged without a complete
# first-draw result, so none of them could say which draw broke. If b434's
# second submission hangs, the boot still answers the twelve-stage question.
#
# WHAT IS IDENTICAL: vertex page address, vertex count 72, the stream itself,
# the state, the target, the colour. WHAT DIFFERS: the twelve blocks sit at
# y=680 instead of y=600.
#
# PRE-REGISTERED
#
#   sub 1  (the control -- must reproduce b433 exactly)
#     12 solid x 1,320            15,840 new dwords
#     + splash 4,120              19,960 total
#     samples at 2.0000           31,680
#     box                         r360-643 c27-452
#     probes slot0 / slot11       400 / 400
#
#   sub 2
#     same 15,840 new dwords      after2 = 35,800 total
#     box                         r360-723 c27-452  (min from the splash)
#     fences                      4/4 at dwords 104..107, 0xc3d401f4..f7
#     probes  bar1 slot0 (610-629, 32-51)    400  -- survived the 2nd draw
#             bar2 slot0 (690-709, 32-51)    400  -- was 0 before sub 2
#             bar2 slot11 (690-709, 430-449) 400
#     samples                     31,680 if ZPASS_DONE copies-and-clears,
#                                 63,360 if it accumulates
#
#   TWO DRAWS           sub2 4/4, d2 ~15,840, probes 400/400/400
#   FENCES BUT NO PIXELS sub2 4/4, d2 ~0 -- CP walked, RB did not store
#   SECOND WEDGED       sub2 <4/4 -- the second submission stalls
#   PARTIAL             anything else; the numbers say which way
#
# THE ONE AMBIGUITY, named before the boot: if samples read 63,360, that is
# either an accumulating counter or the CP having re-walked sub 1's stream.
# This boot cannot separate those, because a re-walk repaints bar 1 white on
# white and the count does not move. If 63,360 appears, the next boot makes
# sub 2 draw six blocks instead of twelve -- a different fragment count is
# what tells the two apart.
#
# THE SCREEN. Twelve white blocks, then a second row of twelve below them.
# A second row that appears is a second submission that worked.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b434}"
LIVE_SECS="${2:-30}"
RING_SECS="${3:-70}"
RECOVERY="out/recovery-b1.img"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

recover() {
    local attempt
    echo "=== recovery: if fastboot is reachable, flash the safe image ==="
    for attempt in 1 2 3; do
        if wait_fastboot 40; then
            if fb fastboot flash boot "$RECOVERY" >/tmp/flash-rec.log 2>&1; then
                fb fastboot reboot >/dev/null 2>&1
                echo "    RECOVERED - safe image (op2_gpu=0) flashed and booted"
                return 0
            fi
        fi
        echo "    recovery attempt ${attempt}: no fastboot"
        sleep 3
    done
    echo "    (device left as-is; b434 submits twice, so a wedge is possible)"
    return 0
}
trap recover EXIT

flash_boot() {
    local img="$1" attempt
    for attempt in 1 2 3; do
        if fb fastboot flash boot "$img" > /tmp/flash.log 2>&1; then
            tail -2 /tmp/flash.log
            return 0
        fi
        echo "    flash attempt ${attempt} FAILED:"
        grep -a "FAILED\|error" /tmp/flash.log | sed 's/^/      /'
        fb fastboot reboot-bootloader >/dev/null 2>&1
        sleep 14
        wait_fastboot 90 || return 1
        sleep 2
    done
    return 1
}

SHOW='b434 ALL TWELVE\|b434 vb\|b434 geom64\|b434 geompan\|b434 before:\|b434 after:\|b434 later:\|b434 probes:\|b434 panel draw\|b434 extended wait\|b434 fences\|b434 samples\|b434 NO VERDICT\|b434 NOTHING DREW\|b434 ALL TWELVE SOLID\|b434 ELEVEN AND A RING\|b434 ELSEWHERE\|b434 AND IT WAS PAINTED\|will not map\|b434 sub2\|b434 after2:\|b434 probes bar1\|b434 TWO DRAWS\|b434 FENCES BUT NO PIXELS\|b434 SECOND WEDGED\|b434 PARTIAL\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped'

preflight() {
    local img="$1" bad=0 dump=/tmp/b434-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b434 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b434 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b434 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b434 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b434 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b434 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b434 probes:" "$dump"; then
        echo "!! $img is missing the probe line -- the shape test did not"
        echo "   compile in, and without it the count alone cannot tell a"
        echo "   triangle from a rectangle."
        bad=1
    fi
    if ! grep -q "VFD_INDEX_MAX" "$dump"; then
        echo "!! $img is missing the VFD_INDEX_MAX line -- the derived bound"
        echo "   that admits index 1 did not compile in, and a bound of 0"
        echo "   would answer 'one vertex' before the fetch is asked."
        bad=1
    fi
    if ! grep -q "b434 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b434 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b434 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b434 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b434 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b434-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b434 banner, bar geometry, probes"
echo "    the sub-2 prediction, both sub-2 verdicts and the second scan all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b434, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b434-b1.img; then
    echo "!! could not flash - NOT capturing (a stale ring would lie)"; exit 2
fi
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"

echo "    --- boot 1: sub 1 (the control), then sub 2 ---"
# The SMMU post-draw line and the ladder are NOT filtered for: with
# A306_D4_PANEL_TGT=1 the panel block ends in an unconditional return, so
# everything after it is dead code and -O2 removes it, strings included.
# They are absent from the image, not silent on the wire.
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /'

# No second boot. A replay needs op2_maxboot to be reached, and the panel probe
# returns from drawSysmem after its submissions, so the reporter never arms the
# replay -- measured in b428, b431, b432 and b433. The window below is the SAME
# boot, captured later, to catch the GPU reporter's 60 s re-log if the first
# window ended before it.
echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"

echo "    --- later window: anything the first capture missed ---"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
