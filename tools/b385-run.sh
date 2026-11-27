#!/bin/bash
# b385: take the page draw OUT of second position, and make the sample counter
# measure it. Two confounds removed, no new register.
#
# WHY THIS AND NOT THE STATUS-PAGE BUFFER
#
# The note carried into this boot said "b385: point BUF_BASE at the status
# page". That experiment has already been run. 2026-11-26.md and 2026-11-27.md
# both record it, verbatim:
#
#   page draw into 0x91ce9400 (status page): idle=1 at=216 rptr 216->334
#   fences 4/4 changed 0 first 4294967295=0x00000000 red -1, predicted dw 0
#
# 4/4 fences and nothing in the page. So the buffer is not the variable that is
# left to try, and re-running it would spend a cycle to reproduce a known line.
#
# WHAT HAS NOT BEEN TRIED, AND IS A DEFECT IN THE EXPERIMENT
#
#  1. THE PAGE DRAW HAS ALWAYS BEEN SUBMISSION TWO. The guard comment in
#     drawSysmem() says it outright -- "the page draw below is a *second*
#     submission" -- and this project has paid for that repeatedly: b328's
#     three identical rungs went 3/3 then 2/3, b339's sub2 read 2/4, b367's
#     two scratch writes ahead of the draw turned 4/4 into 0/4. The one
#     question the driver exists to answer has never been asked under the
#     condition the driver itself insists on.
#
#  2. THE SAMPLE COUNTER HAS NEVER MEASURED THE PAGE DRAW. RB_SAMPLE_COUNT is
#     armed inside op2_c3_sysmem_stream, which BOTH the ladder and the page
#     draw call, and nothing resets it between them. ZPASS_DONE copies the
#     cumulative count. That is why 0x0010c000 is byte-identical across b380
#     (point draw), b382 (packed-base point draw) and b383 (64x64 resolve):
#     three different page draws, one number, because the number belongs to
#     the ladder. So "fragments reach the RB" was never established for the
#     page draw -- only for the ladder, which nobody doubts.
#
# b385 turns the ladder off (A306_D4_RUN_LADDER 0) and changes the page draw
# from A306_D4_CLEAR to A306_D4_RECT_FULL. The second change is required for
# the first to mean anything: RB_COPY_CLEAR is a copy-engine op that
# rasterises nothing, so it can never produce a sample. RECT_FULL is the same
# 64x64 rectlist without the copy registers -- DI_PT_RECTLIST,
# DI_SRC_SEL_IMMEDIATE, no vertex shader, no constant file, no VFD fetch
# (fd3_gmem.c:283-291 uses the same shape).
#
# 64x64 at RGBA8 = 4,096 fragments. That is the expected counter value.
#
# PRE-REGISTERED READINGS
#
#   counter 4096 + target red     the ladder was the blocker. The colour path
#                                 works when the draw is first; every earlier
#                                 silence was measured behind a 1,024-point
#                                 draw that had already dirtied the state.
#   counter nonzero + target
#     unchanged                   fragments reach the RB and are counted, and
#                                 the store still does not happen. This is the
#                                 classic reading, now for the first time free
#                                 of the ladder. Next stop is GRAS/PC/SP
#                                 output routing and ENABLE_GMEM (bit 13,
#                                 fd3_gmem.c:889, never set on a fragment draw
#                                 by this driver).
#   counter 0 (written, all 0)    the rectlist produces no fragments that pass.
#                                 Then the fault is upstream of the colour
#                                 unit -- depth/stencil/scissor kill or the
#                                 rectlist itself -- not the store.
#   counter not written at all    ZPASS_DONE did not retire. The instrument
#                                 failed and nothing about fragments is
#                                 readable this boot.
#
# The target scan is unchanged and still runs: the ladder buffer is
# pattern-filled and scanned outside the ladder loop, so `changed 0` over
# 128 KiB remains a statement about the page draw's own write.
#
# Safety: dword 384.. of a 1,024-dword page holds the counters; the page draw
# targets the ladder buffer at +64 KiB, not the status page, so nothing here
# can overwrite a fence.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b385}"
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
    echo "    (device left as-is; b385 keeps the wedge guard, and with the"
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

SHOW='b385 first-submission\|wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|SAMPLE raw2\|sample counter\|FRAGMENTS REACHED\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b385, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b385-b1.img; then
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
