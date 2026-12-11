# b435: THE FRAME LOOP -- twelve submissions, one every 400 ms.
#
# b434 answered "can the ring be reused" with yes: two submissions in one boot,
# the second queued at WPTR, both 4/4, both exactly 15,840 fragments, and the
# screen showed two rows of twelve. This asks the question that answer was for.
#
# Can the driver submit again and again, separated in time, while the rest of
# the kernel runs -- interrupts, the console painting, other drivers booting?
#
# WHAT IS DIFFERENT FROM b434, and why each one matters:
#
#   time      400 ms between frames. Each submission starts on a pipe that has
#             been idle for a while, not one that drained a microsecond ago. A
#             driver that only works back-to-back passes b434 and fails here.
#   count     each frame draws ONE block, so VFD_INDEX_MAX is 5, not 71. The
#             vertex count has been 72 for two boots; a second value that still
#             produces the right fragment count is worth more than a third boot
#             at 72.
#   ring      12 more streams of 138 dwords: WPTR 374 -> 2,030 of the 4,096 the
#             CP can address. No wrap, so "no room" cannot happen.
#
# WHAT IS UNCHANGED: sub 1 and sub 2 are still drawn first, exactly as b434 drew
# them, so the boot carries its own control. If those two numbers move, the boot
# is not comparable and the loop cannot be read.
#
# ONE INSTRUMENT WAS REPAIRED FIRST. The sample counters live at dword 384 --
# byte 1,536, cache line 24 -- and op2_c3_sysmem_run flushes 512 bytes, which
# stops at line 7. Every read of them since b380 came from the CPU's cache, and
# b434 could not show it because both of its submissions produced 15,840: a
# stale read prints the same number as a fresh one. The read is now invalidated
# explicitly. If the control below reads something other than 31,680, the old
# value was stale and this is the first honest read of it.
#
# PRE-REGISTERED
#
#   sub 1 (control)   15,840 new dwords, box r360-643 c27-452, probes 400/400,
#                     sample counter 31,680
#   sub 2 (control)   +15,840, box r360-723, probes 400/400/400, fences 4/4 at
#                     dwords 104..107
#
#   the loop
#     per frame       fences 4/4 at dwords 108..111, values 0xc3d40258 upward
#                     in steps of 4
#     per frame       sample counter exactly 1,320 (one 30x44 block)
#     per frame       1,320 new dwords
#     wptr            ends at 2,030
#     after 3         box r360-783 c27-452; added 15,840
#     probes          frame 0  (750-769, 32-51)   400
#                     frame 11 (750-769, 430-449) 400
#
#   LOOP RAN             12 of 12 frames 4/4 and 1,320 fragments each
#   LOOP STALLED         fewer than 12 reached 4/4 -- the loop stops
#   LOOP RAN, FRAGMENTS ODD  all 4/4 but the counter disagreed somewhere
#
# THE SCREEN. Two rows of twelve from b434, and below them a third row that
# fills in one block every 400 ms over 4.8 seconds. That is the first thing this
# driver will have done that can be watched happening rather than inspected
# afterwards.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b435}"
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
    echo "    (device left as-is; b435 submits twice, so a wedge is possible)"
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

SHOW='b435 ALL TWELVE\|b435 vb\|b435 geom64\|b435 geompan\|b435 before:\|b435 after:\|b435 later:\|b435 probes:\|b435 panel draw\|b435 extended wait\|b435 fences\|b435 samples\|b435 NO VERDICT\|b435 NOTHING DREW\|b435 ALL TWELVE SOLID\|b435 ELEVEN AND A RING\|b435 ELSEWHERE\|b435 AND IT WAS PAINTED\|will not map\|b435 sub2\|b435 after2:\|b435 probes bar1\|b435 TWO DRAWS\|b435 FENCES BUT NO PIXELS\|b435 SECOND WEDGED\|b435 PARTIAL\|b435 loop:\|b435 frame\|b435 after3:\|b435 LOOP RAN\|b435 LOOP STALLED\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped'

preflight() {
    local img="$1" bad=0 dump=/tmp/b435-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b435 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b435 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b435 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b435 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b435 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b435 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b435 probes:" "$dump"; then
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
    if ! grep -q "b435 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b435 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b435 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b435 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b435 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b435 loop:" "$dump"; then
        echo "!! $img does NOT carry the loop banner -- the frame loop did not"
        echo "   compile in, so the image is b434 with a new name."
        bad=1
    fi
    if ! grep -q "b435 LOOP RAN --" "$dump"; then
        echo "!! $img is missing the positive verdict for the loop."
        bad=1
    fi
    if ! grep -q "b435 LOOP STALLED" "$dump"; then
        echo "!! $img is missing the stalled verdict -- a loop that stops at"
        echo "   frame 7 could not be told from one that never started."
        bad=1
    fi
    if ! grep -q "b435 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan -- the measurement that"
        echo "   says the twelve frames reached the panel."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b435-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b435 banner, bar geometry, probes"
echo "    the sub-2 prediction, both sub-2 verdicts, the loop banner, both"
echo "    loop verdicts and the post-loop scan all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b435, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b435-b1.img; then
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
