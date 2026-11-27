#!/bin/bash
# b380: the sample counter -- do fragments reach the RB at all?
#
# WHAT THIS ANSWERS
#
# b379 excluded the last explanation in which the write happened but never
# arrived (both SMMU contexts bypass, no fault logged across the draw). What
# remains is two: no fragment reaches the RB's store, or the store is disabled
# inside the RB. Register comparison cannot separate them. A counter can.
#
# RB_SAMPLE_COUNT_ADDR + RB_SAMPLE_COUNT_CONTROL.COPY + ZPASS_DONE is fd3's
# occlusion-query mechanism (fd3_query.c:30-60), so it is documented hardware.
#
#   counters still 0xdeadbeef   ZPASS_DONE never wrote -- instrument failed
#   counters written, sum 0     fragments arrived and were killed before the
#                               store -> depth, stencil or scissor
#   counters written, sum > 0   fragments arrived and passed -> the fault is
#                               the store itself
#
# The draw is unchanged from b377/b379 (one 4092 px point, 4/4, control at
# +48 KiB). The counter is armed before the draw, flushed after
# CP_WAIT_FOR_IDLE, and read before the memory scan.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b380}"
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
    echo "    (device left as-is; b380 has the wedge guard, so a failed rung"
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

SHOW='wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|wrote NOTHING\|SAMPLE counters\|ZPASS_DONE did not write\|sample counter\|FRAGMENTS REACHED\|SMMU logged no fault\|b367 witness: dw48\|step 0/1\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b380, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b380-b1.img; then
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
