#!/bin/bash
# b387: what colour does the RB actually store? A four-channel probe.
#
# b386 WON THE MAIN QUESTION -- the RB writes colour to system memory:
# 4,097 changed dwords in a 64x64 target (4,096 pixels + the CP control),
# fences 4/4, no fault, SMMU clean, no panic.
#
# But the stored dword was 0x00ff0000 and the fragment shader is `mov r0 <- c0`
# with c0 = (1.0, 0.0, 0.0, 1.0). NO permutation of a (1,0,0,1) input can
# produce a dword with a single 0xff byte -- the input has two 1.0 channels and
# the output has one. So either the channel order is exotic, or the stored dword
# is not the fragment colour at all, and (1,0,0,1) cannot separate those.
#
# (0.25, 0.5, 0.75, 1.0) can. As RGBA8 UNORM that is (0x40, 0x80, 0xbf, 0xff):
#
#   identity RGBA (bytes 40 80 bf ff)   dword 0xffbf8040
#   reversed ABGR (bytes ff bf 80 40)   dword 0x4080bfff
#   a value that is NOT a permutation of {40,80,bf,ff} means the stored dword
#   is not the fragment colour -- a much larger finding than a swap.
#
# Three raw dumps, not one summary value: the first row, row 1 and row 2 (so the
# 256-byte pitch is checked, since row 1 must start at dword 64), and the last
# row. Uniformity across all of them means the FS colour is reaching the store;
# a gradient or a repeating pattern means it is not.
#
# PRE-REGISTERED READINGS
#
#   0xffbf8040 everywhere    identity RGBA. The store and the format are
#                            correct, and A306_TGT_RED (0xff0000ff) was simply
#                            the wrong constant -- fix the constant, done.
#   a permutation of the
#     four bytes             a channel swap; the permutation names it, and
#                            COLOR_SWAP in RB_MRT[0].BUF_INFO is the knob.
#   anything else            the stored dword is not the fragment colour. Then
#                            find what writes it before touching anything else.
#   nothing written          the draw regressed; compare against b386 before
#                            reading anything else.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b387}"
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
    echo "    (device left as-is; b387 keeps the wedge guard, and with the"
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

SHOW='b387 point draw\|b387 pixels\|wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|SAMPLE raw2\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b387, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b387-b1.img; then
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
