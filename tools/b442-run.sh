# b442: THE PRIMITIVES -- what the 2,065 us per submission is made of.
#
# b441 removed the 400 ms delay and measured 2,065 us per submission, +-1.7%
# over 35 submissions and two different lap sizes. A spread that tight is a
# fixed wait, not work. The code names four candidates, all constants:
#
#   the fence poll in op2_c3_sysmem_run checks the status page, then waits
#   IODelay(1000) before looking again. b441's witness lines read "2 samples",
#   so the fence was already there on the second look and the submission paid a
#   FULL millisecond to find out.
#
#   four IODelay(100) per submission -- one before the append, three around the
#   WPTR write.
#
#   op2_flush_dcache(ring, 32 KiB) -- 1,024 lines cleaned and invalidated on
#   the CPU, every submission, for a stream 138 dwords long.
#
#   three IOLog lines from the b346/b367 witness, which runs per submission.
#
# This boot measures them instead of arguing about them. Nothing else changes.
#
# PRE-REGISTERED
#
#   d100           ~100 us     (documented as microseconds)
#   d1000        ~1,000 us
#   flush32K      100-250 us
#   flush512        <5 us
#
#   so 2,065 us = 1,000 poll + 400 (4 x 100) + ~150 flush + text and register
#   reads. The poll is HALF, the fixed delays a fifth, the flush under a tenth.
#
#   and every pixel verdict must still hold exactly: 19/19 and 16/16 at 4/4,
#   every increment 1,320, wrap at 2,996 and 1,104, rptr 0 both times,
#   added 12 on the wrap phase. This boot changes no drawing.
#
#   POLL    d1000 ~= 1,000 us -- the poll's granularity is the cost and b443
#           replaces it with a graduated poll.
#   DELAYS  d100 ~= 1,000 us -- the port treats IODelay's argument as
#           milliseconds, and 4 x 1 ms would contradict the 2,065 us total.
#   FLUSH   flush32K > 1,000 us -- the CPU's dcache clean, not the CP, is the
#           ceiling, and the fix is to flush 552 bytes instead of 32 KiB.
#
# THE SCREEN. Unchanged from b441: the same two rows, the same walk right, back
# to slot 5 and forward to slot 9, all inside a tenth of a second.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b442}"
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
    echo "    (device left as-is; b442 submits twice, so a wedge is possible)"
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

SHOW='b442 ALL TWELVE\|b442 vb\|b442 geom64\|b442 geompan\|b442 before:\|b442 after:\|b442 later:\|b442 probes:\|b442 panel draw\|b442 extended wait\|b442 fences\|b442 samples\|b442 NO VERDICT\|b442 NOTHING DREW\|b442 ALL TWELVE SOLID\|b442 ELSEWHERE\|will not map\|b442 sub2\|b442 after2:\|b442 probes bar1\|b442 TWO DRAWS\|b442 FENCES BUT NO PIXELS\|b442 SECOND WEDGED\|b442 PARTIAL\|b442 anim:\|b442 frame\|b442 after3:\|b442 MOTION\|b442 TRAIL\|b442 STALLED\|b442 wrap:\|b442 wrap \|b442 primitives\|b442 rate anim\|b442 rate wrap\|b442 after4:\|b442 WRAPPED\|b442 NO WRAP\|b442 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped'

preflight() {
    local img="$1" bad=0 dump=/tmp/b442-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b442 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b442 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b442 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b442 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b442 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b442 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b442 probes:" "$dump"; then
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
    if ! grep -q "b442 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b442 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b442 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b442 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b442 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b442 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b442 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b442 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b442 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b442 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    if ! grep -q "b442 wrap %u" "$dump"; then
        echo "!! $img is missing the per-lap line. Note the pattern is"
        echo "   'wrap %u', not 'wrap 0': the lap number is an argument, so a"
        echo "   filter looking for a digit would never match and would hide"
        echo "   the one line that says what RPTR settled on."
        bad=1
    fi
    if ! grep -q "b442 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b442 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b442 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b442 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "b442 rate anim" "$dump"; then
        echo "!! $img is missing the animation rate line -- the timing did"
        echo "   not compile in, so this boot measures nothing."
        bad=1
    fi
    if ! grep -q "b442 rate wrap" "$dump"; then
        echo "!! $img is missing the wrap rate line -- lap 2's cost cannot be"
        echo "   compared with lap 1's."
        bad=1
    fi
    if ! grep -q "b442 primitives" "$dump"; then
        echo "!! $img is missing the primitives line -- this boot would"
        echo "   measure the pixels again and learn nothing about the 2 ms."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b442-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b442 banner, bar geometry, probes"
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

echo "=== boot 1: flash b442, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b442-b1.img; then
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
