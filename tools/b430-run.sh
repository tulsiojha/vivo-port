# b430: b429's triangle, with b429's probe instrument fixed.
#
# b429 DREW THE TRIANGLE. Its own scan says so:
#
#   before  4,120 dwords, box r360-479 c143-276      (LK's splash)
#   after  48,970 dwords, box r360-799 c101-399
#   delta  44,850 new dwords inside a 300x300 box    (49.8%, not 100%)
#   fences 4/4, samples sum 89,700
#
# and then it PANICKED, three lines later, inside the probe that was supposed
# to make that conclusion unfakeable. The probe passed A306_PANEL_PITCH -- 1920,
# the pitch in BYTES -- to a helper that indexes in DWORDS, so row 683 read
# dword 1,311,759 of a 409,920-dword mapping, 3.2x past the end. The draw had
# already happened; the crash destroyed only the verdict line.
#
# WHAT CHANGED: A306_PANEL_W (480) instead of A306_PANEL_PITCH, and the helper
# now takes the buffer's dword length and refuses indices beyond it, so a unit
# mistake prints a number instead of a backtrace. The DRAW is untouched:
# PRIM_TYPE 4, three vertices, same buffer, same everything.
#
# This boot exists to answer one question: do the two 64x64 probes agree with
# the count? If they do, the shape test is an instrument and not an inference.
#
# PRE-REGISTERED
#
#   b430 probes: filled 4096 of 4096, empty 0 of 4096
#       the triangle covers the bottom-left corner of its box and not the
#       top-right. Both numbers are the extreme possible values, so this is
#       the one measurement a square cannot imitate.
#   b430 A TRIANGLE  box r360-799 c101-399, ~44,850 new dwords
#       the count is b429's, reproduced. minCol 101 and not 100 is the
#       rasteriser's left-edge fill rule: one column of 300 pixels, which is
#       exactly the 300 dwords b429 came up short by.
#   b430 A FULL RECTANGLE
#       impossible without a code change; if it appears, the image is stale.
#
# The predicted box is again the UNION with the splash (r360-479 c143-276),
# because the scan walks the whole panel. The triangle's own box is
# r500-799 c101-399.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b430}"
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
    echo "    (device left as-is; there is one submission this boot, not two)"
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

SHOW='b430 TRIANGLE\|b430 vb\|b430 geom64\|b430 geompan\|b430 before:\|b430 after:\|b430 later:\|b430 probes:\|b430 panel draw\|b430 extended wait\|b430 fences\|b430 samples\|b430 NO VERDICT\|b430 NOTHING DREW\|b430 A TRIANGLE\|b430 A FULL RECTANGLE\|b430 POINTS, NOT\|b430 ELSEWHERE\|b430 AND IT WAS PAINTED\|b430 will not map\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b430-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b430 TRIANGLE" "$dump"; then
        echo "!! $img does NOT carry the b430 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b430 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b430 A TRIANGLE" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b430 A FULL RECTANGLE" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b430 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b430 probes:" "$dump"; then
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
    if ! grep -q "b430 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b430-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b430 banner, probes, index bound"
echo "    geometry control, the shape verdicts and the bounding-box line all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b430, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b430-b1.img; then
    echo "!! could not flash - NOT capturing (a stale ring would lie)"; exit 2
fi
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"

echo "    --- boot 1: geometry control, then the box ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /'

echo "=== boot 2: ring replay, capture ${RING_SECS}s from the same port ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"

echo "    --- boot 2: the same lines, from the replay ---"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
