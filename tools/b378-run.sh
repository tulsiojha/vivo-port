#!/bin/bash
# b378: the resolve pass -- can the RB write to system memory at all?
#
# WHAT THIS ANSWERS
#
# Every write this project has attempted goes through RB_MRT[0]: GRAS emits a
# fragment, the RB applies the ROP and stores it at BUF_BASE. b377 closed the
# "is the scan honest" question with a control dword, so `changed 0` now means
# the fragment is lost between GRAS and the RB.
#
# RB_COPY_RESOLVE is a different engine -- fd3's primary way of getting pixels
# into memory (render to GMEM, then resolve, fd3_gmem.c:330-350). It is known
# to work on a3xx silicon and it writes RB_COPY_DEST_BASE whether or not a
# fragment was ever produced. Its source is uninitialised GMEM; that does not
# matter, because a copy that runs overwrites the destination with *something*.
#
#   THE RESOLVE WROTE          the RB's sysmem write path works -> every
#                              `changed 0` is about the fragment path only,
#                              and GMEM+resolve becomes the driver's shape
#   THE RESOLVE WROTE NOTHING  the RB cannot write to sysmem in any mode this
#                              driver can configure -> the fragment work was
#                              aimed one stage too far downstream
#   WIDE CONTROL MISSING       the boot proves nothing
#
# The control sits at +48 KiB, not +32 KiB: a 64x64 bin at 4 B/px is 16 KiB,
# so the old position was inside the resolve's own destination and the subject
# would have clobbered its own control.
#
# WHY BOOT 2 IS CAPTURED FROM THE SERIAL PORT AND NOT AFTER A FASTBOOT WAIT
#
# This image resets into the ring replay, not into the bootloader. Boot 2 is
# the same port reopened for a fixed window with the replay underneath.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b378}"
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
    echo "    (device left as-is; b378 has the wedge guard, so a failed rung"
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

SHOW='resolve pass: submitting\|resolve: fences\|RESOLVE into\|WIDE CONTROL MISSING\|THE RESOLVE WROTE\|resolve wrote NOTHING\|THE RESOLVE WROTE NOTHING\|b367 witness: dw48\|step 0/1\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b378, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b378-b1.img; then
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
