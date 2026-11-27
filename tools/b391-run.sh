#!/bin/bash
# b391: 512 points. Is the RB writing per PIXEL or per POINT?
#
# b390 ran with ONE index and none of its three branches fired: the sample
# counter read 0 and the window changed exactly 1 dword, which was the CP
# control at +49152. Zero data dwords. A 1-index draw produces no fragments at
# all -- a fact about 1-index draws, and it cannot discriminate anything.
#
# AND b390's PREMISE WAS WRONG, in b390's own comment. It said
# "GRAS_SU_POINT_SIZE is 1.0 px (0x10, b373)". The driver writes 0xffc0 = 4092
# px (ptSize at :5205, unconditional; GRAS_SU_POINT_MINMAX 0xffc00010 agrees).
# 1.0 px was a b373 rung that b374 deliberately reverted for write pressure.
#
# So one point covers the whole 64x64 target and b386's 4,096 dwords is exactly
# what ONE point should write. The "1,024 x 4 dwords = 16 bytes per point"
# arithmetic b390 was built on is a COINCIDENCE: 64*64 = 4,096 and
# 1,024 * 16 B = 16,384 B = the target size. Both models predict 4,096 at
# 1,024 points. No boot so far could have separated them.
#
# Halving the count does separate them, because the two models diverge:
#
#   2,048 dwords, rows 0..31 changed, rows 32..63 still 0xa5a5a5a5
#       the write is 16 bytes PER POINT at a 16-byte stride from BUF_BASE.
#       The RB is not storing fragments, and the "colour" is a per-vertex
#       quantity. This also explains the 32-byte period differently: it would
#       be per-point data, not per-pixel colour.
#
#   4,096 dwords, whole target, same 32-byte period
#       the write is PER PIXEL and independent of the point count past one.
#       Then b386/b387/b388 are a fragment store whose VALUE is wrong, and
#       coverage, addressing and pitch are already right -- the fault is the
#       value alone, which is a much smaller place than it has ever been.
#
#   counter 0 / changed 1       the 512-point draw produced nothing, i.e. the
#                               4,096 dwords need more than 512 points, and
#                               the threshold itself becomes the measurement
#   fences < 4/4                the submission did not retire; discard the
#                               reading and compare against b386 before
#                               concluding anything (b390's lesson)
#
# The row dump reads row 0 AND row 40, so a half-covered target shows up as a
# boundary in the log instead of being inferred from a total.
#
# One variable: A306_D4_POINTS_HALF 512 (was 1,024 via A306_D4_MANY_POINTS).
# Nothing else in the stream changed.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b391}"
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
    echo "    (device left as-is; the ladder is off, so there is no second"
    echo "     submission to guard against)"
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

SHOW='b391 [0-9]* points\|b391 row\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b391-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   The first b391 attempt shipped the default op2_gpu=1, booted stage A"
        echo "   only, and produced zero C3Y lines in 100 s of capture. Rebuild with:"
        echo "     BASE_CMDLINE=\"... op2_gpu=6143\" MAXBOOT1=300 DEADLINE1=280 ./tools/mkimages.sh"
        bad=1
    fi
    if ! grep -q "b391" "$dump"; then
        echo "!! $img does NOT carry the b391 strings -- stale package."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b391-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b391 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b391, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b391-b1.img; then
    echo "!! could not flash - NOT capturing (a stale ring would lie)"; exit 2
fi
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"

echo "    --- boot 1: the pre-registration, then the verdict ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /'

echo "=== boot 2: ring replay, capture ${RING_SECS}s from the same port ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"

echo "    --- boot 2: the same lines, from the replay ---"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
