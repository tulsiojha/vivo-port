#!/bin/bash
# b384: does RB_COPY_CLEAR write DEST_BASE? -- the only RB write that needs no
# fragment pipeline.
#
# b382 and b383 leave a clean split. The RB's sample counter lands in memory
# (8 dwords, an RB write that works); fragments are counted; the draw retires
# 4/4; the SMMU drops nothing. The colour store never fires -- not with the
# base packed correctly (b382), not through fd3's full gmem2mem block (b383).
# Every operation that needs the fragment pipeline to emit output fails, and
# the one that does not succeeds.
#
# RB_COPY_CLEAR (MODE 2) clears DEST_BASE to RB_CLEAR_COLOR_DW0..3, the four
# registers immediately before RB_COPY_CONTROL. No rasterisation, no shader,
# no GMEM content. The clear pattern (11223344 55667788 99aabbcc ddeeff00)
# appears in no buffer this driver owns, so a hit cannot be confused with the
# fill pattern, the shader's red, b348's calibration or the CP control.
#
#   the clear colour appears    the copy engine can write memory, and the
#                               fault is exactly the fragment -> colour
#                               stage. Next stop is GRAS/PC/SP output
#                               routing, not the RB
#   only the control dword      the copy engine cannot write memory either,
#                               and "the RB can write memory" needs narrowing
#
# Pre-registered risk: fd3 never uses RB_COPY_CLEAR, so a silent result is as
# uninformative as b378's was. Mitigated by the same RB_COPY_CONTROL group,
# the same rectlist that b362/b383 retire 4/4, and the CP control dword.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b384}"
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
    echo "    (device left as-is; b384 keeps the wedge guard, so a failed"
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

SHOW='b384 RB_COPY_CLEAR\|wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|SAMPLE raw2\|sample counter\|FRAGMENTS REACHED\|probing RB_MODE_CONTROL\|GMEM_BYPASS readback\|GMEM_BYPASS EXISTS\|GMEM_BYPASS DOES NOT\|SMMU logged no fault\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b384, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b384-b1.img; then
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
