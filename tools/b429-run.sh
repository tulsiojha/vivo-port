# b429: a shape that is not a square. PRIM_TYPE 9 -> 4, three vertices.
#
# b428 closed the fetch: two vertices came out of a buffer and landed as two
# squares in box r137-714 c57-424, exactly as predicted, count exactly additive
# (32,768 + 4,120 = 36,888, residual 0), and the screen showed both.
#
# WHAT IS STILL UNPROVEN is that the pipe can draw anything whose outline is
# not a rectangle. Every fragment this project has ever produced came from a
# POINT SPRITE, and a point sprite is a square of side GRAS_SU_POINT_SIZE.
#
# ONE VARIABLE: VGT_DRAW_INITIATOR's PRIM_TYPE, 9 (DI_PT_POINTLIST) -> 4
# (DI_PT_TRILIST). Everything else is b428's: the fetch group, the vertex
# program, the fragment program, the constants, the target, the viewport, the
# clip control and the fence layout.
#
# THREE VERTICES, NOT SIX. Six would be a rectangle, and a rectangle is what a
# sprite already draws. A right triangle with the right angle at the top-left,
# legs 300 px, hypotenuse from (400,500) to (100,800):
#
#   v0 (100.5,500.5)  v1 (400.5,500.5)  v2 (100.5,800.5)
#   covered = rows 500..799, cols 100..399, px + py <= 899
#   bbox    = r500-799 c100-399, of which 45,150 px (50.2%) are white
#
# The two 64x64 probes are the discriminator and its control:
#
#   filled  rows 500-563 cols 100-163   4096 expected  (inside the triangle)
#   empty   rows 620-683 cols 336-399      0 expected  (outside it)
#
# A square covering the same box fills BOTH. That is the property no number of
# point sprites can imitate, and it is why the probes, not the count, decide.
#
# The measured box will be the UNION with LK's splash (r360-479 c143-276), so
# it reads r360-799 c100-399 and the delta count is 45,150 against a panel
# total of 49,270. Comparing the raw total to 45,150 would blame the draw for
# 4,120 dwords it never owned.
#
# PRE-REGISTERED
#
#   geom64   fdim=0x00100040 info=0x00100008 binw=0x00000020 sc=0x003f003f
#       unchanged for the fifth boot.
#   VFD_INDEX_MAX=0x00000002
#       numIdx-1 for three vertices; a bound of 1 would drop the last vertex
#       and turn the triangle into a line.
#   PC_PRIM_VTX_CNTL=0x00000240
#       already PC_DRAW_TRIANGLES at bits 5..7 and 8..10, so the pipe's
#       polygon mode has said "triangles" for a hundred boots while the
#       initiator said "points". The initiator is what the rasteriser obeys.
#   fences 4/4, samples sum ~90,300 if the counter stays at 2.0 per fragment
#
#   A TRIANGLE        box r360-799 c100-399, 45,150 new dwords, probes 4096/0
#       the box is half empty and the empty corner is the hypotenuse's.
#   A FULL RECTANGLE  same box, ~90,000 new dwords, probes 4096/4096
#       the vertices are fine and PRIM_TYPE 4 was ignored as a list.
#   POINTS, NOT A SHAPE  box r437-853 c37-464, ~49,152 new dwords, probes 4096/0
#       the initiator still said POINTLIST: three 128 px sprites. Same count
#       order as the triangle, different box -- which is why the box is read.
#   NOTHING DREW / NO VERDICT
#       no pixel, or the stream stopped. Read the fences first.
#
# THE SCREEN. One white right triangle in the lower-left half of the panel,
# with a black diagonal from its top-right corner down to its bottom-left --
# and the top-right half of its box empty. Anything rectangular means the
# primitive was not obeyed.
#
# No control dword, no ladder, no wide draw, no confirmation. One submission
# per boot (b328, b339, b367).
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b429}"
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

SHOW='b429 TRIANGLE\|b429 vb\|b429 geom64\|b429 geompan\|b429 before:\|b429 after:\|b429 later:\|b429 probes:\|b429 panel draw\|b429 extended wait\|b429 fences\|b429 samples\|b429 NO VERDICT\|b429 NOTHING DREW\|b429 A TRIANGLE\|b429 A FULL RECTANGLE\|b429 POINTS, NOT\|b429 ELSEWHERE\|b429 AND IT WAS PAINTED\|b429 will not map\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b429-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b429 TRIANGLE" "$dump"; then
        echo "!! $img does NOT carry the b429 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b429 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b429 A TRIANGLE" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b429 A FULL RECTANGLE" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b429 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b429 probes:" "$dump"; then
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
    if ! grep -q "b429 after:" "$dump"; then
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

if ! preflight out/b429-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b429 banner, probes, index bound"
echo "    geometry control, the shape verdicts and the bounding-box line all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b429, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b429-b1.img; then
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
