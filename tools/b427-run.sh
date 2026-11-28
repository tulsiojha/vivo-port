# b427: the vertex moves. c0 -> the panel centre, and the point shrinks to 256 px.
#
# b426 closed the "can the GPU write the panel" question: 8 points, 4/4 fences,
# 409,920 of 409,920 dwords 0xffffffff, and a verdict that fired on its own.
# What the panel has never shown is GEOMETRY -- every draw in this project puts
# the vertex at dword 0 of the target.
#
# THE PREMISE OF b422/b423 WAS WRONG, AND THE ARITHMETIC SHOWS IT.
# b422 ran a 1.0 px point and read the vertex at `dw 0`, then concluded the VS
# was not reading kVsConst (0.5, 0.5), because (0.5,0.5) "should" land at
# dw 1007 or 3055. That arithmetic belongs to the 31.5/32 viewport. The live
# stream does not use it:
#
#   vpOne in op2_c3_sysmem_stream:  XOFFSET 0.0, XSCALE 1.0, YOFFSET 0.0,
#                                   YSCALE 1.0            (b361 made it 1:1)
#   GRAS_CL_CLIP_CNTL = 0x003b0000: VP_XFORM_DISABLE | PERSP_DIVISION_DISABLE
#
# so the shader's output IS the window coordinate:
#
#   window = c0.xy * 1.0 + 0.0 = c0.xy
#   (0.5, 0.5) -> pixel (0,0) -> dw 0        <- exactly what b422 measured
#
# `dw 0` was the CORRECT prediction, not a fault. This is the same class of
# mistake as reading A306_D4_CENTRE_DW's comment instead of its array, and it
# survived three boots because no boot ever moved the constant.
#
# ONE VARIABLE: kVsConst (0.5, 0.5) -> (240.5, 427.5), the panel centre.
#
#   240.5 = 0x43708000   427.5 = 0x43d5c000
#   -> pixel (240, 427) -> dw 427*480 + 240 = 205,200
#
# The point must shrink for this to be readable: 4092 px covers a 480x854
# target from anywhere inside it, so the fill would be identical either way.
# 256 px (0x1000 in fixed radix 4) is a 256x256 square that is either in the
# middle of the screen or in its top-left corner. That is a size change, and
# it is forced by the question rather than chosen.
#
# PRE-REGISTERED
#
#   geom64   fdim=0x00100040 info=0x00100008 binw=0x00000020 sc=0x003f003f
#       unchanged for the third boot. If it moved, the indirection broke.
#   fences 4/4, no extended wait
#       8 points x 256x256 = 524,288 fragments, far under the 300 ms budget
#       (b426 did 3.3 M inside it). samples sum should be ~1,048,576, i.e.
#       2 per pixel per point, the ratio b426 measured exactly.
#
#   THE VERTEX MOVED        box starts at r>=200 c>=100
#       c0 reaches the shader and the viewport is 1:1. b422's reading is
#       withdrawn, the geometry question is closed, and the next work is
#       content rather than plumbing.
#   STILL AT THE CORNER     box starts at r<64 c<64
#       the vertex did not follow c0 even though the FS follows its own
#       constant. b422's reading stands after all, and the VS constant path
#       is the fault -- a much more specific place than "the VS".
#   ELSEWHERE
#       it moved, but not to the constant. Viewport or clip control, and the
#       box in the log says where it went.
#   NOTHING DREW
#       256 px is too small to produce a fragment, or the draw did not
#       retire. The sample counter separates those two.
#
# THE SCREEN. A 256x256 white square in the middle of the panel, or in its
# top-left corner. Both are visible; only one is the prediction.
#
# No control dword, no ladder, no wide draw, no confirmation. One submission
# per boot (b328, b339, b367).
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b427}"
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

SHOW='b427 THE VERTEX MOVES\|b427 geom64\|b427 geompan\|b427 before:\|b427 after:\|b427 later:\|b427 panel draw\|b427 extended wait\|b427 fences\|b427 samples\|b427 NO VERDICT\|b427 NOTHING DREW\|b427 THE VERTEX MOVED\|b427 STILL AT THE CORNER\|b427 ELSEWHERE\|b427 AND IT WAS PAINTED\|b427 will not map\|C3D: groups\|C3D: stopped\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b427-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b427 THE VERTEX MOVES" "$dump"; then
        echo "!! $img does NOT carry the b427 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b427 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b427 THE VERTEX MOVED" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b427 STILL AT THE CORNER" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b427 after:" "$dump"; then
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

if ! preflight out/b427-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b427 banner, geometry"
echo "    control, both verdicts and the bounding-box line all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b427, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b427-b1.img; then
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
