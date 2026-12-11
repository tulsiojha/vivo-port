# b437: THE ERASE -- can the driver take a pixel away?
#
# b436 drew twelve blocks in twelve places and the screen showed a row, not
# motion. The reason is not speed: every draw this driver has ever issued only
# ADDS white. A frame can be drawn somewhere new; the previous one cannot be
# taken away. Until it can, animation is accumulation at a higher rate.
#
# Three ways to erase exist on this chip and two are ruled out before the boot:
# RB_COPY_CLEAR (A306_D4_CLEAR) is a GMEM copy-clear and this target is sysmem;
# a CP_MEM_WRITE per pixel is 1,320 writes = 3,960 dwords, the whole ring for
# one 30x44 block.
#
# What is left is the fragment shader's own output -- and the one thing that
# makes it cheap: the FS constants are emitted INLINE in the ring
# (CP_STATE_SRC_DIRECT), not fetched from the constant page. A different colour
# is different ring bytes, and the CP re-reads the ring on every submission --
# fourteen different streams have now run, so that is measured, not assumed. No
# new address, no fetch-cache hazard, no invalidate packet.
#
# THE SEQUENCE. Three submissions, and the third is the point:
#
#   s=0  white block at x=27        probe x27 -> 400
#   s=1  the SAME rectangle, the    probe x27 -> 0
#        same vertices, the same
#        address+64, but a ZERO
#        constant block
#   s=2  white block at x=63        probe x27 -> 0, x63 -> 400
#
# The panel must end with ONE block, at the second position. If the erase
# works the total is the b434 baseline plus 1,320, not plus 2,640.
#
# Each step gets its own vertex address because b436 measured the fetch to be
# cached per address, and step 1's vertices are byte-identical to step 0's --
# reusing the address would draw step 0's data and prove nothing.
#
# PRE-REGISTERED
#
#   sub 1 (control)  15,840 new dwords, box r360-643 c27-452, probes 400/400
#   sub 2 (control)  +15,840, box r360-723, probes 400/400/400
#
#   s=0   delta +1,320   x27 400  x63 0
#   s=1   delta -1,320   x27 0    x63 0
#   s=2   delta +1,320   x27 0    x63 400
#   final count       37,184 plus console noise
#
#   ERASED        x27 reads 400, 0, 0 and x63 reads 400
#   NOT ERASED    x27 still 400 after the zero-constant draw -- either the RB
#                 discarded an alpha-0 fragment, or the constant never reached
#                 the FS. The next boot separates those with alpha 1.
#
# THE SCREEN. Two rows of twelve from the controls, and at the bottom a single
# block at x=63 that is the same block that started at x=27. That is one frame
# of motion, and it is the first one.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b437}"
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
    echo "    (device left as-is; b437 submits twice, so a wedge is possible)"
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

SHOW='b437 ALL TWELVE\|b437 vb\|b437 geom64\|b437 geompan\|b437 before:\|b437 after:\|b437 later:\|b437 probes:\|b437 panel draw\|b437 extended wait\|b437 fences\|b437 samples\|b437 NO VERDICT\|b437 NOTHING DREW\|b437 ALL TWELVE SOLID\|b437 ELSEWHERE\|will not map\|b437 sub2\|b437 after2:\|b437 probes bar1\|b437 TWO DRAWS\|b437 FENCES BUT NO PIXELS\|b437 SECOND WEDGED\|b437 PARTIAL\|b437 erase:\|b437 step\|b437 ERASED\|b437 NOT ERASED\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped'

preflight() {
    local img="$1" bad=0 dump=/tmp/b437-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b437 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b437 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b437 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b437 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b437 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b437 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b437 probes:" "$dump"; then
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
    if ! grep -q "b437 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b437 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b437 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b437 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b437 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b437 erase:" "$dump"; then
        echo "!! $img does NOT carry the erase banner -- the three-step"
        echo "   sequence did not compile in, so the image is b436 renamed."
        bad=1
    fi
    if ! grep -q "b437 ERASED" "$dump"; then
        echo "!! $img is missing the positive verdict for the erase."
        bad=1
    fi
    if ! grep -q "b437 NOT ERASED" "$dump"; then
        echo "!! $img is missing the negative verdict -- an erase that did"
        echo "   nothing could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b437 step %u (" "$dump"; then
        echo "!! $img is missing the per-step line -- the three deltas and"
        echo "   the two probes are the measurement."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b437-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b437 banner, bar geometry, probes"
echo "    the sub-2 prediction, both sub-2 verdicts, the loop banner, both"
echo "    the erase banner, both erase verdicts and the per-step line"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b437, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b437-b1.img; then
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
