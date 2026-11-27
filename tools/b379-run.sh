#!/bin/bash
# b379: ask the SMMU, after the draws, whether the GPU faulted.
#
# WHAT THIS ANSWERS
#
# Every write path comes out empty while CP_MEM_WRITE lands in the same buffer
# through the same physical address. A dropped SMMU transaction looks exactly
# like that from the CPU: the write never arrives, AHB_ERROR_STATUS does not
# move (the SMMU terminates the transaction itself), and no GPU fault bit sets.
#
# C1 read CB0/CB1 FSR and FAR once, before any draw, and both were 0 -- so a
# fault logged now is this driver's, and FAR names the address the RB tried to
# touch, which is the one thing a memory scan cannot tell us.
#
#   FSR nonzero, FAR near the target   the write path works, the address is wrong
#   FSR nonzero, FAR elsewhere         the RB writes where it has no right to
#   FSR zero                           the RB is not issuing the write at all
#
# The global SMMU registers are secure and reading them resets the SoC. The
# context banks are not, and C1 already maps them.
#
# The draw is unchanged from b377 -- one 4092 px point, 4/4, control at +48 KiB
# -- so this boot is a strict superset of a shape that has run identically
# twice. The instrument adds six register reads and no packets.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b379}"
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
    echo "    (device left as-is; b379 has the wedge guard, so a failed rung"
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

SHOW='wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|wrote NOTHING\|CB%u after draws\|THE SMMU FAULTED\|SMMU logged no fault\|b367 witness: dw48\|step 0/1\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b379, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b379-b1.img; then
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
