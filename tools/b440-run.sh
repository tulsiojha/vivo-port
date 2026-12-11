# b440: THE WRAP -- the ring becomes circular, and motion stops being capped.
#
# b439 finished its animation with WPTR at 2,996 of the 4,096 dwords the CP can
# address. op2_gpu_ring_append refuses the twenty-ninth submission and logs
# "ring full", so fourteen frames is the whole of motion on this driver. That
# is the ceiling, and it is not a drawing problem.
#
# The driver has never wrapped. Three boots died trying (b316, b317, b318) --
# but none of them wrapped. Each wrote WPTR below RPTR while the gap between
# them still held old streams, so the CP computed a delta of nearly a whole
# ring and walked stale packets. The rule "WPTR never goes backwards" was
# learned from those and is correct only for a driver that leaves gaps.
#
# The CP's work is (WPTR - RPTR) mod 4,096. That is right if and only if every
# dword between RPTR and WPTR was written, in order, with something safe. So:
# PAD the rest of the ring with a one-dword no-op, THEN write WPTR = 0.
#
# TWO laps, and the second is the one that matters. Lap 1 wraps at 2,996, where
# the 1,100 dwords above have never been written -- already zero, so the pad is
# a formality. Lap 2 wraps at 1,104, where the 2,992 dwords above hold b439's
# own animation streams: real draws, real fences. That is the case every lap
# after the first is in, and it is the case b316 died in. A driver that only
# survives lap 1 has not wrapped a ring, it has wrapped a zero page.
#
# PRE-REGISTERED
#
#   sub 1 (control)  15,840 new dwords, box r360-643 c27-452, probes 400/400
#   sub 2 (control)  +15,840, box r360-723, probes 400/400/400
#   anim (b439)      19 submissions, wptr 374 -> 2,996, probes 0/0/400
#
#   lap 1            wptr in 2,996, pad 1,100, rptr out 0
#   lap 1 frames     4, walking slots 9 -> 8 -> 7 -> 6 -> 5
#   lap 2            wptr in 1,104, pad 2,992, rptr out 0
#   lap 2 frames     4, walking slots 5 -> 6 -> 7 -> 8 -> 9
#
#   submissions      16, every one 4/4 fences and +1,320 fragments
#   final wptr       1,104   (8 x 138, counted from 0)
#   final panel      ONE block at slot 9 (cols 351..380)
#
#   probes           slot 0 (32-51) 0, slot 5 (140-159) 0, slot 9 (355-374) 400
#
#   WRAPPED     16/16 4/4, all increments 1,320, rptr 0 after BOTH laps,
#               wptr back to 1,104, probes 0/0/400. Motion is unbounded.
#   NO WRAP     "ring full"/"ring inconsistent", or rptr still >= 2,996.
#               RPTR is monotonic here and the re-arm needs CP_RB_RPTR_WR.
#   STALE       fences 4/4 but fragments wrong or pixels outside the box: the
#               pad did not cover what the CP walked on the way round.
#
# THE SCREEN. Two rows of twelve, then the b439 walk from the left edge to the
# right, then it walks back to slot 5 and forward again to slot 9 -- the second
# half of that is drawing into a ring that has already been round once.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b440}"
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
    echo "    (device left as-is; b440 submits twice, so a wedge is possible)"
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

SHOW='b440 ALL TWELVE\|b440 vb\|b440 geom64\|b440 geompan\|b440 before:\|b440 after:\|b440 later:\|b440 probes:\|b440 panel draw\|b440 extended wait\|b440 fences\|b440 samples\|b440 NO VERDICT\|b440 NOTHING DREW\|b440 ALL TWELVE SOLID\|b440 ELSEWHERE\|will not map\|b440 sub2\|b440 after2:\|b440 probes bar1\|b440 TWO DRAWS\|b440 FENCES BUT NO PIXELS\|b440 SECOND WEDGED\|b440 PARTIAL\|b440 anim:\|b440 frame\|b440 after3:\|b440 MOTION\|b440 TRAIL\|b440 STALLED\|b440 wrap:\|b440 wrap \|b440 after4:\|b440 WRAPPED\|b440 NO WRAP\|b440 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped'

preflight() {
    local img="$1" bad=0 dump=/tmp/b440-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b440 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b440 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b440 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b440 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b440 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b440 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b440 probes:" "$dump"; then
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
    if ! grep -q "b440 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b440 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b440 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b440 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b440 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b440 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b440 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b440 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b440 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b440 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    if ! grep -q "b440 wrap %u" "$dump"; then
        echo "!! $img is missing the per-lap line. Note the pattern is"
        echo "   'wrap %u', not 'wrap 0': the lap number is an argument, so a"
        echo "   filter looking for a digit would never match and would hide"
        echo "   the one line that says what RPTR settled on."
        bad=1
    fi
    if ! grep -q "b440 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b440 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b440 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b440 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b440-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b440 banner, bar geometry, probes"
echo "    the sub-2 prediction, both sub-2 verdicts, the loop banner, both"
echo "    the animation banner, both verdicts and the post-loop scan, then the"
echo "    wrap banner, the per-lap line, all three wrap verdicts and the"
echo "    post-wrap scan"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b440, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b440-b1.img; then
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
