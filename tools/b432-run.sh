# b432: a DIAMOND -- six vertices, two triangles, no axis aligned edge.
#
# b431 drew the scoreboard: a 12-slot bar, 11 solid and 1 hollow, and the user
# saw it ("11 filled 1 hollow rectangle"). The hollow slot was the only stage
# this port had never demonstrated: a shape whose edges are DIAGONAL.
#
#   centre (240,660), R 140
#   v0 (240,520) v1 (380,660) v2 (240,800)   triangle 0
#   v3 (240,520) v4 (100,660) v5 (240,800)   triangle 1
#
# Placed at y 520..800, BELOW LK's splash (r360-479), so the total is the
# diamond plus the splash with no overlap to reason about.
#
# PRE-REGISTERED, computed with b430's strict fill rule rather than idealised:
#
#   area      38,920 px      2R^2 is 39,200 -- the edge costs 280
#   box       r521-798 c101-378   278 x 278, not 281: the four tips are single
#             points on the boundary and the strict rule drops them
#   fraction  50.4% of the box; a rectangle is 100%
#   panel     43,040 total, 38,920 new
#   samples   77,840 at 2.0000 per fragment
#
#   centre probe rows 650-669 cols 230-249   400 of 400
#   corner probe rows 525-544 cols 355-374     0 of 400
#
#   A DIAMOND   probes 400/0, ~38,920 new dwords
#   A SQUARE    probes 400/400 -- the two triangles covered a rectangle
#   ELSEWHERE   neither; the box says which way
#
# THE SCREEN. A white diamond, roughly 280 px across, below the middle of the
# panel. That is the twelfth stage, and the bar's hollow slot is now accounted
# for.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b432}"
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

SHOW='b432 DIAMOND\|b432 vb\|b432 geom64\|b432 geompan\|b432 before:\|b432 after:\|b432 later:\|b432 probes:\|b432 panel draw\|b432 extended wait\|b432 fences\|b432 samples\|b432 NO VERDICT\|b432 NOTHING DREW\|b432 A DIAMOND\|b432 A SQUARE\|b432 ELSEWHERE\|b432 AND IT WAS PAINTED\|b432 will not map\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b432-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b432 DIAMOND" "$dump"; then
        echo "!! $img does NOT carry the b432 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b432 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b432 A DIAMOND" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b432 A SQUARE" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b432 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b432 probes:" "$dump"; then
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
    if ! grep -q "b432 after:" "$dump"; then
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

if ! preflight out/b432-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b432 banner, diamond geometry, probes"
echo "    geometry control, the shape verdicts and the bounding-box line all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b432, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b432-b1.img; then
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
