# b428: the vertex comes out of a BUFFER. Two vertices, one fetch, one box.
#
# b427 closed geometry on the panel: c0 -> (240.5,427.5) put a 256x256 white
# square at r300-555 c113-368, centre dw 205,200, predicted 205,200 -- off by
# zero -- and the screen showed it. Colour, size and position are chosen
# values now, not probe values.
#
# WHAT HAS NEVER RUN IS THE VFD's OTHER JOB. Every vertex in this project came
# from a CONSTANT: the decode has only ever been fd3's zero-attribute group --
# CONSTFILL on, FETCHSIZE 0, one filled component into r0 -- so the VS read c0
# and never read memory. Nothing beyond a full-screen quad is possible until a
# vertex can be fetched, and one vertex cannot prove a fetch: a fetch that
# always returns the same bytes is indistinguishable from a constant.
#
# TWO VERTICES, THEREFORE. Tightly packed float32x2 at stride 8:
#
#   v0 (120.5, 200.5)   -> pixel (120,200) -> r137-264 c57-184
#   v1 (360.5, 650.5)   -> pixel (360,650) -> r587-714 c297-424
#   union                                   r137-714 c57-424
#
# 128 px sprites (0x800 in fixed radix 4) so the two do not touch and neither
# overlaps the splash, which contributes 4,120 white dwords in r360-479
# c143-276 and sits inside the union.
#
# ONE VARIABLE: the VFD group and the vertex program, together.
#
#   FETCH   FETCHSIZE(fs-1)=7  BUFSTRIDE 8  INDEXCODE 0  STEPRATE 1
#   DECODE  CONSTFILL CLEAR    WRITEMASK 3  VFMT_32_32_FLOAT 1  REGID 4
#           SHIFTCNT(fs)=8     LASTCOMPVALID
#   CTL0    TOTALATTRTOVS 2    PACKETSIZE 2  DECCNT 1  FETCHCNT 1
#   VS      mov r0.x,r1.x ; mov r0.y,r1.y ; mov r0.z,c0.z ; mov r0.w,c0.w
#
# FETCHSIZE is bytes-1 and SHIFTCNT is bytes -- adjacent fields, two
# conventions. DECODE.CONSTFILL is bit 4 and must be CLEAR or no fetch happens
# at all. A306_VS_TOTAL_IN follows the decode to 2, because the SP's
# outstanding-input count and the VFD's promise must agree (b350).
#
# The fragment stage, the target, the viewport, the clip control and the fence
# layout are b427's, unchanged. The FS keeps kIr3FsProbe on its own page, so
# the fill is still 0xffffffff.
#
# PRE-REGISTERED
#
#   geom64   fdim=0x00100040 info=0x00100008 binw=0x00000020 sc=0x003f003f
#       unchanged for the fourth boot. If it moved, the indirection broke.
#   b428 vb page 0x........
#       the vertex page exists and has an address. A zero here means the
#       allocation failed and the boot refuses to draw rather than fetch
#       from address 0.
#   VFD_INDEX_MAX=0x00000001
#       derived as numIdx-1, because a two-vertex draw names index 1 and a
#       bound of 0 would answer "no second vertex" before the fetch is asked.
#   fences 4/4, no extended wait
#       2 x 16,384 px = 65,536 fragments, a fifth of b427. samples sum
#       should be 131,072 if the counter keeps its exact 2.0 per pixel per
#       point.
#
#   BOTH VERTICES FETCHED    box r137-714 c57-424, ~36,888 dwords
#       v1's square is there as well as v0's, which only a real second vertex
#       can produce. Geometry is data from here on.
#   ONE VERTEX, INDEX STUCK  box r137-479 c57-276, ~20,504 dwords
#       the fetch works and the index does not advance: STEPRATE, INDEXCODE
#       or VFD_INDEX_MAX. One register, and the log names which.
#   AT THE CORNER            box r0-479 c0-276, ~20,504 dwords
#       r1 arrived as zero, so the decode delivered nothing: CONSTFILL still
#       set, FETCHSIZE 0, or the address wrong. Note this is NOT "the
#       constant again" -- the VS no longer reads c0 for x and y.
#   ELSEWHERE
#       the position came from somewhere: FORMAT, SHIFTCNT or BUFSTRIDE.
#   NOTHING DREW / NO VERDICT
#       the draw produced no pixel, or the stream stopped. Read the fences.
#
# THE SCREEN. Two white squares, one above the other: one at about a quarter
# of the way down, one at about three quarters. If only one appears, the
# index did not advance. If neither, the fetch did not happen.
#
# No control dword, no ladder, no wide draw, no confirmation. One submission
# per boot (b328, b339, b367).
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b428}"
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

SHOW='b428 VERTEX FROM A BUFFER\|b428 vb\|b428 geom64\|b428 geompan\|b428 before:\|b428 after:\|b428 later:\|b428 panel draw\|b428 extended wait\|b428 fences\|b428 samples\|b428 NO VERDICT\|b428 NOTHING DREW\|b428 BOTH VERTICES\|b428 ONE VERTEX\|b428 AT THE CORNER\|b428 ELSEWHERE\|b428 AND IT WAS PAINTED\|b428 will not map\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b428-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b428 VERTEX FROM A BUFFER" "$dump"; then
        echo "!! $img does NOT carry the b428 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b428 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b428 BOTH VERTICES FETCHED" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b428 AT THE CORNER" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b428 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "VFD_INDEX_MAX" "$dump"; then
        echo "!! $img is missing the VFD_INDEX_MAX line -- the derived bound"
        echo "   that admits index 1 did not compile in, and a bound of 0"
        echo "   would answer 'one vertex' before the fetch is asked."
        bad=1
    fi
    if ! grep -q "b428 after:" "$dump"; then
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

if ! preflight out/b428-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b428 banner, vertex page, index bound"
echo "    geometry control, both verdicts and the bounding-box line all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b428, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b428-b1.img; then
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
