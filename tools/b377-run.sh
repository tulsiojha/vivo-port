#!/bin/bash
# b377: the wide scan gets a control dword, and stops allocating.
#
# WHAT THIS ANSWERS
#
# b374b/b375/b376 all scanned 1-4 MiB around a base set at +64 KiB and all
# reported `changed 0`. All three also failed to reach the root-media wait,
# and the one thing they share is an IOMallocContiguous taken during the
# platform-expert stage. The instrument was changing the experiment.
#
# b377 removes the allocation -- the target is the ladder buffer's spare
# window at +64 KiB, already contiguous and already pattern-filled -- and
# adds the thing every previous wide scan lacked: a control dword.
#
# The same submission that draws also writes 0xdeadbe01 by CP_MEM_WRITE to
# +32768 of the window, through the exact `tgtPhys` that goes into
# BUF_BASE. So:
#
#   control present, nothing else   the window is live and the scan is
#                                   honest -> the RB wrote nothing
#   control missing                 the scan proves NOTHING this boot, and
#                                   the verdict says so instead of
#                                   reporting a false negative
#
# Both scans are reported: `window changed` (the measurement, offsets
# window-relative so `red 0` means what it means in every ladder step) and
# `outside` (a write that missed the window by a little).
#
# WHY BOOT 2 IS CAPTURED FROM THE SERIAL PORT AND NOT AFTER A FASTBOOT WAIT
#
# This image resets into the ring replay, not into the bootloader. Boot 2 is
# the same port reopened for a fixed window with the replay underneath.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b377}"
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
    echo "    (device left as-is; b377 has the wedge guard, so a failed rung"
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

SHOW='wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|the RB WROTE\|wrote NOTHING\|PAGE CONFIRMED\|b367 witness: dw48\|step 0/1\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b377, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b377-b1.img; then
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
