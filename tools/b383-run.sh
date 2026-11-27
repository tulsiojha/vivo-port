#!/bin/bash
# b383: does fd3's gmem2mem resolve, written out in full, copy GMEM to memory?
#
# b382 removed the last addressing explanation: with BUF_BASE correctly packed
# as (addr>>5)<<4 the target was STILL silent in a single submission in which
# the RB's own sample counter fired (8/16 dwords). So fragments arrive, the RB
# can write memory (the counter itself is an RB write that lands), and the
# colour store still never happens.
#
# That leaves one architectural explanation: the colour is going to GMEM.
# GMEM_BYPASS (bit 7) reads back correctly (b381) but a register that tracks
# is not a datapath that honours it. fd3's own answer to "get pixels out of
# GMEM" is RB_COPY_RESOLVE, and b378 tried it with five of the fifteen
# registers fd3_emit_tile_gmem2mem (fd3_gmem.c:350) writes.
#
# b383 writes all fifteen, in fd3's order, including the two that decide
# whether the copy has any geometry at all: GRAS_CL_VPORT (without it a
# rectlist covers nothing) and VFD_INDEX_MIN..INDEX_OFFSET = 0,2,0,0.
#
# The one substitution: fd3 draws DI_PT_RECTLIST with AUTO_INDEX and two
# vertices from a real vbuf through its solid program. This driver's VS places
# its vertex from constants and ignores attributes, so AUTO_INDEX would
# collapse to a point; the immediate rectlist carries the same 64x64 extent.
#
#   target changes by ~16 KiB    the resolve fires. The colour WAS going to
#                                GMEM, and the next boot renders to GMEM on
#                                purpose (ENABLE_GMEM + BUF_BASE = GMEM offset)
#                                and resolves it out -- that is the whole
#                                pipeline, and it ends with a pixel in memory
#   only the control dword       the resolve is silent even fully configured.
#                                Then the substitution above is the suspect,
#                                not the RB
#   control missing              no conclusion; the scan proves nothing
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b383}"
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
    echo "    (device left as-is; b383 keeps the wedge guard, so a failed"
    echo "     submission returns instead of cascading into a second one)"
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

SHOW='b383 RESOLVE PASS\|wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|SAMPLE raw2\|sample counter\|FRAGMENTS REACHED\|probing RB_MODE_CONTROL\|GMEM_BYPASS readback\|GMEM_BYPASS EXISTS\|GMEM_BYPASS DOES NOT\|SMMU logged no fault\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b383, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b383-b1.img; then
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
