#!/bin/bash
# b386: the POINT draw as the page draw, still as the first submission.
#
# b385 ANSWERED ITS QUESTION, THE OTHER WAY
#
# As the first and only submission, the 64x64 immediate rectlist wrote the
# sample counter (8 of 16 dwords) and EVERY WRITTEN DWORD WAS ZERO:
#
#   SAMPLE counters: written 8/16 first +0=0x00000000
#   SAMPLE raw:  00000000 x8
#   SAMPLE raw2: deadbeef x8        (never written)
#
# So the rectlist produces no fragments at all. Not fragments that fail to
# store -- no samples. (The "FRAGMENTS REACHED THE RB" line in that boot was a
# driver bug: `sum` added dwords 0,4,8,12 while only 0..7 are written, so two
# 0xdeadbeef fill dwords made a zero counter read as nonzero. Fixed.)
#
# THAT VOIDS THE RECTLIST AS AN INSTRUMENT, AND WITH IT THREE BOOTS
#
#   b362  immediate rectlist        silent -- nothing to store
#   b383  fd3's full gmem2mem       silent -- same rectlist
#   b384  RB_COPY_CLEAR             silent -- same rectlist, and a copy op
#
# All three retired 4/4 and all three were read as "the RB will not store".
# A 4/4 fence says the CP walked past the draw packet; it says nothing about
# pixels. The store was never tested by any of them.
#
# WHAT HAS ACTUALLY PRODUCED FRAGMENTS
#
# Exactly one draw: CP_DRAW_INDX, auto-indexed, vertex placed by the shader
# from constants. As the ladder's step 0 it produced 1,097,728 samples for
# 1,024 points. It has never been measured as the PAGE draw with a clean
# counter -- b380 and b382 used it, but as submission two behind the ladder,
# so the reading was the ladder's and their `changed 0` was never attributable
# to the page draw.
#
# b386 is that draw, with the ladder still off: A306_D4_MANY_POINTS as the page
# draw, first and only submission, counter armed inside the same stream.
#
# PRE-REGISTERED READINGS
#
#   counter nonzero + target unchanged   THE STORE IS THE FAULT, measured
#       correctly for the first time. Next: ENABLE_GMEM (RB_RENDER_CONTROL
#       bit 13), which fd3 sets for mem2gmem (fd3_gmem.c:889) and which this
#       driver has never set on a fragment draw.
#   counter nonzero + target red         solved -- the rectlist was the only
#       thing wrong, and every earlier silence was the rectlist's.
#   counter zero                         the point draw produces nothing as a
#       page draw either, so the difference from the ladder is in the page
#       stream's STATE, not the draw. Compare the two streams register by
#       register from that point.
#   counter not written                  ZPASS_DONE did not retire; instrument
#       failed and nothing about fragments is readable this boot.
#
# Expected magnitude if the ladder's rate holds: ~1,072 samples per point, so
# 1,024 points is ~1.1 M (0x0010c000). A value in that neighbourhood also
# confirms the counter is now measuring THIS draw and not something earlier.
#
# Safety: unchanged from b385. The target is the ladder buffer at +64 KiB,
# the allocation is 128 KiB, the control dword lands at +49,152 B, and the
# status page is never a render target -- so no fence can be overwritten.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b386}"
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
    echo "    (device left as-is; b386 keeps the wedge guard, and with the"
    echo "     ladder off there is no second submission to guard against)"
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

SHOW='b386 point draw\|wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|SAMPLE raw2\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b386, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b386-b1.img; then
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
