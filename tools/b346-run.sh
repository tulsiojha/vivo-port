#!/bin/bash
# b346: stop asking the CP whether the pipe ran, and fix BIN_WIDTH.
#
# b345 returned `fences 4/4 changed 0` on both boots, so fd3's restore set --
# five undocumented enables, two PVT words, CP_INVALIDATE_STATE -- is excluded
# as a class.
#
# What is left is a question no boot has ever asked directly. Every result
# since b331 is a CP-level fact: the ring was fetched, the fences landed, the
# ME is idle, rptr == wptr. None of them says the pipe executed. The
# instrument for that was a CP_EVENT_WRITE timestamp, banned since b337
# because it wedges the CP when a draw is in flight -- six boots were spent
# measuring the instrument instead of the pipe.
#
# b346 adds no packet. It samples RBBM_STATUS from the CPU in a tight loop
# while the fence is outstanding, 400 samples per millisecond, OR-ed:
#
#   bit 15 VBIF_BUSY   bit 16 TSE_BUSY   bit 17 RAS_BUSY   bit 18 RB_BUSY
#   bit 0  HI_BUSY     bit 1  CP_ME     bit 2  CP_PFP     bit 14 CP_NRT
#
# It cannot change the stream, so it cannot cause the failure it measures.
#
# The point count goes to 65,536 for the same reason. A single point retires
# in microseconds and the OR would read 0 whether the pipe ran or not -- a
# probe whose failure mode matches its success mode, which b327 and b336 both
# paid for. All 65,536 vertices are the same point (the VS reads its position
# from constants), so the predicted pixel does not move.
#
# One correctness fix rides along: RB_RENDER_CONTROL.BIN_WIDTH. fd3 patches it
# to fd_resource_pitch / cpp -- pixels, not bytes (fd3_gmem.c:739/771) -- so a
# 64-pixel target wants 0x20. The point path wrote 0; the page path already
# wrote 0x20, so this alone cannot be the whole fault, but 0 gives the RB no
# row stride at all.
#
# Read it as:
#
#   pipe_busy_or != 0   the front end and rasteriser ran. The draw reaches
#                       the pipe and the fault is downstream -- the RB's
#                       write configuration, not the vertex path.
#   pipe 0, cp != 0     the CP executed the stream and the pipe never
#                       asserted. The draw is discarded before rasterisation:
#                       PC / VFD / VSC, not the RB.
#   both 0              the instrument is blind. Raise the count; conclude
#                       nothing.
#
# Fence dwords: step 48..51, confirmation 52..55, canary 72, page 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b346}"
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
