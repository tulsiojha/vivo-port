#!/bin/bash
# b381: does RB_MODE_CONTROL.GMEM_BYPASS exist on this chip?
#
# b380 settled the rasteriser -- the RB's own sample counter moved, so
# fragments reach it. The store is what fails, and the one field in the store
# path never shown to be *implementable* is bit 7, GMEM_BYPASS. b366 probed
# this register with 0x8081 and got a "wrong" readback, but 0x8081 sets bit 0,
# which is not a defined field -- so that probe proved nothing about bit 7.
#
#   bit 7 tracks   the bypass is real; the store is wrong elsewhere
#   bit 7 stuck 0  the RB cannot bypass GMEM. Every fragment landed in GMEM,
#                  the target could never have changed, and fd3's GMEM +
#                  RB_COPY_RESOLVE architecture is the only one available.
#
# Two instruments, neither changing the draw: the sixteen raw counter dwords
# (b380's 1,097,728 is 268x the expected 4,092 and its shape is unexplained)
# and the bit-7 probe, which runs last and restores 0x8080.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b381}"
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
    echo "    (device left as-is; b381 has the wedge guard, so a failed rung"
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

SHOW='wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|wrote NOTHING\|SAMPLE counters\|SAMPLE raw\|FRAGMENTS REACHED\|sample counter\|probing RB_MODE_CONTROL\|GMEM_BYPASS readback\|GMEM_BYPASS EXISTS\|GMEM_BYPASS DOES NOT\|SMMU logged no fault\|step 0/1\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b381, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b381-b1.img; then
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
