#!/bin/bash
# b342: RB_MSAA_CONTROL.SAMPLE_MASK -- the field that was never written.
#
# b337-b341 narrowed the fault to one sentence: the draw retires (4/4, me=0),
# the state matches fd3 in every field that has been compared, and no fragment
# reaches the RB -- not even into the status page, which every fence proves the
# GPU can write.
#
# This boot has a concrete difference, found by dumping the register the state
# groups never touched:
#
#   RB_MSAA_CONTROL (0x20c2), a3xx.xml:
#     DISABLE      pos 10
#     SAMPLES      12:15
#     SAMPLE_MASK  16:31        <-- we have written 0 since 2c
#
#   fd3_emit.c:871 (restore, once per batch) and fd3_gmem.c:220 both send
#     DISABLE | SAMPLES(MSAA_ONE) | SAMPLE_MASK(0xffff)   = 0xffff0400
#
# SAMPLE_MASK 0 means no sample is covered, so the RB discards every fragment
# with no fault: the draw retires, the pipe is idle, and the target is
# untouched. That is the signature every boot in this project has produced,
# and the register was invisible because every group that was compared only
# checked SAMPLES (0 = one sample, which is right).
#
# The second change is a measurement fix, not a hypothesis. The point is at
# NDC (-31/32, -31/32) and the viewport is translate 31.5, scale +/-32:
#
#   YSCALE -32 -> y_win 62.5 -> row 62 -> byte 15872
#   YSCALE +32 -> y_win  0.5 -> row  0 -> byte 0
#
# The page draw's window is 1024 bytes (four rows), so its pixel at row 62 was
# 15 KiB outside anything it scans: "changed 0" there was arithmetically
# guaranteed and b340/b341's reading of it rests on the ladder's 64 KiB
# windows instead. With +32 the predicted dword is really dword 0, and the
# ladder (back on, one rung) scans 16K dwords rather than 768.
#
# Read it as:
#
#   changed 1, red 0    the sample mask was it: one point, one pixel, first
#                       dword of the target
#   changed 0           the mask is not it either, and the fragment is lost
#                       upstream of the RB -- VS dispatch or VPC routing
#   changed N elsewhere the RB writes, but the mapping is not what the
#                       viewport says; the dword index names the mapping
#
# Fence dwords: step 48..51, confirmation 52..55, canary 72, page 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b342}"
LIVE_SECS="${2:-30}"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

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

start_boot() {
    local img="$1" out="$2" secs="$3"
    rm -f "$out"
    if ! flash_boot "$img"; then
        echo "!! could not flash $img - NOT capturing (a stale ring would lie)"
        return 1
    fi
    fb fastboot reboot >/dev/null 2>&1
    python3 tools/m2-capture.py "$secs" "$out" >/dev/null 2>&1
    echo "    $out: $(wc -c < "$out" 2>/dev/null) bytes"
}

echo "=== boot 1 (cap 300), live capture ${LIVE_SECS}s ==="
start_boot out/vivo-xnu-b1.img "/tmp/${TAG}-live.log" "$LIVE_SECS" || exit 2

echo "    --- GPU lines seen live ---"
grep -a "GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -45

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- GPU lines from the ring ---"
grep -a "GPU8916" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -45
echo "done"
