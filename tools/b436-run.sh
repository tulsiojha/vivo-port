# b436: A FRESH ADDRESS PER FRAME -- the vertex fetch is cached.
#
# b435 ran the loop: twelve submissions, one every 400 ms, twelve of twelve 4/4,
# wptr 374 -> 2,030 exactly as predicted, and the fragment counter incrementing
# by exactly 1,320 on every frame. And the panel gained 1,860 dwords -- one
# block -- with frame 0's probe reading 400 and frame 11's reading 0.
#
# All twelve streams were byte-identical: same BUF_BASE, same vertex count, same
# state. The only thing that differed was the CONTENTS of the vertex page, and
# the GPU drew what it had already fetched.
#
# THE VERTEX FETCH IS CACHED. Same address, new contents, old vertices.
#
# So b436 stops asking one address to mean something new. Frame k writes to and
# fetches from `base + k*64`: twelve 64-byte lines, each fetched exactly once in
# the whole boot. A 48-byte block fits in 64, and twelve of them fit in 768
# bytes of the same page.
#
# ONE THING IS ALSO FIXED, and it is mine: b435's verdict compared the sample
# counter to 1,320, which can never be true on a counter that accumulates. It
# printed "FRAGMENTS ODD -- 0 read 1320" over twelve perfect frames. The check
# is now the INCREMENT, which is the only form that is both correct and
# wrap-safe.
#
# PRE-REGISTERED
#
#   sub 1 (control)   15,840 new dwords, box r360-643 c27-452, probes 400/400,
#                     counter 15,840
#   sub 2 (control)   +15,840, box r360-723, probes 400/400/400, counter
#                     31,680 (cumulative -- b435 measured this)
#
#   the loop, 12 frames
#     per frame       fences 4/4 at dwords 108..111
#     per frame       counter increments by exactly 1,320
#     per frame       1,320 new dwords
#     wptr            ends at 2,030
#     after 3         box r360-783 c27-452; added 15,840 plus console noise
#     probes          frame 0  (750-769, 32-51)   400
#                     frame 11 (750-769, 430-449) 400
#
#   LOOP DREW            12/12 4/4, +1,320 each, added 15,000-18,000, 400/400
#   SAME PLACE AGAIN     12/12 and exact fragments, but frame 11's probe is 0 --
#                        a fresh address did NOT defeat the fetch, so the cache
#                        is not per-address and the fix is a CP cache invalidate
#   LOOP STALLED         fewer than 12 frames reached 4/4
#   LOOP RAN, FRAGMENTS ODD  all 4/4 but an increment was not 1,320
#
# THE SCREEN. Two rows of twelve from the controls, then a third row at the
# bottom that fills in one block every 400 ms. If the blocks land in different
# places this time, that row is the first animation on this panel.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b436}"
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
    echo "    (device left as-is; b436 submits twice, so a wedge is possible)"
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

SHOW='b436 ALL TWELVE\|b436 vb\|b436 geom64\|b436 geompan\|b436 before:\|b436 after:\|b436 later:\|b436 probes:\|b436 panel draw\|b436 extended wait\|b436 fences\|b436 samples\|b436 NO VERDICT\|b436 NOTHING DREW\|b436 ALL TWELVE SOLID\|b436 ELEVEN AND A RING\|b436 ELSEWHERE\|b436 AND IT WAS PAINTED\|will not map\|b436 sub2\|b436 after2:\|b436 probes bar1\|b436 TWO DRAWS\|b436 FENCES BUT NO PIXELS\|b436 SECOND WEDGED\|b436 PARTIAL\|b436 loop:\|b436 frame\|b436 after3:\|b436 LOOP RAN\|b436 LOOP STALLED\|b436 SAME PLACE AGAIN\|b436 LOOP PARTIAL\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped'

preflight() {
    local img="$1" bad=0 dump=/tmp/b436-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b436 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b436 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b436 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b436 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b436 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b436 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b436 probes:" "$dump"; then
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
    if ! grep -q "b436 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b436 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b436 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b436 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b436 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b436 loop:" "$dump"; then
        echo "!! $img does NOT carry the loop banner -- the frame loop did not"
        echo "   compile in, so the image is b434 with a new name."
        bad=1
    fi
    if ! grep -q "b436 LOOP DREW" "$dump"; then
        echo "!! $img is missing the positive verdict for the loop."
        bad=1
    fi
    if ! grep -q "b436 LOOP STALLED" "$dump"; then
        echo "!! $img is missing the stalled verdict -- a loop that stops at"
        echo "   frame 7 could not be told from one that never started."
        bad=1
    fi
    if ! grep -q "b436 after3:" "$dump"; then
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

if ! preflight out/b436-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b436 banner, bar geometry, probes"
echo "    the sub-2 prediction, both sub-2 verdicts, the loop banner, both"
echo "    loop verdicts (drew / same place / stalled) and the post-loop scan"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b436, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b436-b1.img; then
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
