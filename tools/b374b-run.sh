#!/bin/bash
# b374b: GRAS_SU_POINT_SIZE 4092 px -> 1.0 px, so the witness sample count is a clock.
#
# WHAT THIS ANSWERS
#
# b372 measured 1,024 points at 4,092 px each: the fence landed at witness
# sample 52, i.e. ~52 ms of draw, every pipe block busy, and `changed 0` in
# both the 64 KiB target and the status page.
#
# That number supports two completely different worlds, and `changed 0` cannot
# tell them apart:
#
#   A  the pipe rasterised 4.19 M fragments and the RB dropped every one
#   B  the pipe never expanded a point into a pixel at all
#
# A 1.0 px point separates them with one variable. Same 1,024 points, same
# state, same target; they cover 1,024 pixels instead of 4,194,304.
#
#   witness ~52 again   the cost is per POINT, not per pixel -> the point is
#                       never expanded -> the fault is in GRAS, upstream of
#                       the RB, and every RB experiment asked the wrong block
#   witness ~1          the cost was the fragments -> fragments ARE produced
#                       and the RB drops them -> the fault is the FS output
#   a pixel appears     first pixel in the project's history, and the 4092 px
#                       point was itself the fault
#
# The witness line is printed before `changed` is scanned, so the timing
# branch is read first.
#
# WHY BOOT 2 IS CAPTURED FROM THE SERIAL PORT AND NOT AFTER A FASTBOOT WAIT
#
# b372's run waited 400 s for fastboot after boot 1 and never got it: this
# image resets into the ring replay, not into the bootloader. So boot 2 is
# taken the way it was taken for b372's result -- reopen the CDC-ACM port for
# a fixed window and let the replay happen underneath.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b374b}"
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
    echo "    (device left as-is; b374b has the wedge guard, so a failed rung"
    echo "     returns instead of cascading into a second submission)"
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

SHOW='wide target\|wide draw: submitting\|wide draw: fences\|WIDE draw into\|the RB WROTE\|wrote NOTHING\|b367 witness: dw48\|step 0/1\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b374b, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b374b-b1.img; then
    echo "!! could not flash - NOT capturing (a stale ring would lie)"; exit 2
fi
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"

echo "    --- boot 1: timing first, then changed ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /'

echo "=== boot 2: ring replay, capture ${RING_SECS}s from the same port ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"

echo "    --- boot 2: the same lines, from the replay ---"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
