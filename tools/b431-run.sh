# b431: the panel draws a PROGRESS BAR -- 11 of 12 GPU stages, one hollow.
#
# b430 proved the primitive: a triangle of 44,850 px, half its box empty, with
# probes reading 3969 and 0 where a square would read 4096 and 4096.
#
# THIS BOOT USES IT. The vertex page is no longer a literal -- op2_c3_vb_bar()
# lays out twelve slots and the draw takes its vertex count from the result.
# Eleven slots are solid (two triangles each); the twelfth is a 2 px ring, so
# the part of the bar that is NOT done is drawn rather than implied.
#
#   slot 30 x 44 px, gap 6, x from 27, y 600..644
#   11 solid x 1,320                    14,520
#   1 ring  1,320 - 26*40                  280
#   drawn                               14,800   (+ splash 4,120 = 18,920)
#
# COORDINATES ARE INTEGERS on purpose. b430 measured the fill rule as "the
# pixel centre must be strictly inside the edge", so a vertex at x.5 loses the
# pixel whose centre sits on it. At integer coordinates a quad from x0 to x1
# covers exactly x0..x1-1 and the areas above are exact.
#
# PRE-REGISTERED
#
#   b431 vb page 0x........, 90 vertices
#       11 x 6 + 4 x 6 = 90. A different number means the layout loop is wrong.
#   VFD_INDEX_MAX=0x00000059
#       numIdx-1 = 89. Derived, so the last slot cannot be clipped silently.
#   b431 probes: solid 400 of 400, hollow 0 of 400
#       slot 0 is solid, slot 11 is a ring. Twelve solid slots read 400/400;
#       eleven slots with the twelfth absent read 0/0. Only the ring gives
#       400 and 0 together, and no arrangement of point sprites does.
#   b431 after: 18920 dwords, box r360-643 c27-452
#       the box is the union with the splash (r360-479 c143-276).
#   fences 4/4, samples sum 29600
#
#   A PROGRESS BAR     probes 400/0, ~14,800 new dwords
#   TWELVE SOLID SLOTS probes 400/400 -- the ring filled its own centre
#   ELEVEN SLOTS       probes 0/0 -- the twelfth was never drawn
#   ELSEWHERE          none of the above; the box says which way
#
# THE SCREEN. A row of eleven white blocks with a hollow white outline where
# the twelfth would be, about two thirds of the way down the panel. That is
# the port's own scoreboard, drawn by the thing it is scoring.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b431}"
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

SHOW='b431 PROGRESS BAR\|b431 vb\|b431 geom64\|b431 geompan\|b431 before:\|b431 after:\|b431 later:\|b431 probes:\|b431 panel draw\|b431 extended wait\|b431 fences\|b431 samples\|b431 NO VERDICT\|b431 NOTHING DREW\|b431 A PROGRESS BAR\|b431 TWELVE SOLID\|b431 ELEVEN SLOTS\|b431 ELSEWHERE\|b431 AND IT WAS PAINTED\|b431 will not map\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b431-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b431 PROGRESS BAR" "$dump"; then
        echo "!! $img does NOT carry the b431 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b431 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b431 A PROGRESS BAR" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b431 ELEVEN SLOTS" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b431 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b431 probes:" "$dump"; then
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
    if ! grep -q "b431 after:" "$dump"; then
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

if ! preflight out/b431-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b431 banner, bar geometry, probes"
echo "    geometry control, the shape verdicts and the bounding-box line all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b431, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b431-b1.img; then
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
