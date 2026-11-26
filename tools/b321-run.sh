#!/bin/bash
# b321: the same five rungs, with a fence that can actually see the pipe.
#
# b320 added HLSQ_FLUSH at step 0 and dropped the 0x21ec write. The flush made
# no observable difference (steps 0-3: fences 3/3, changed 0, same as b319) and
# step 4 -- VPC_ATTR (0x2280) + FS_IMAGE_OUTPUT (0x22f4) -- wedged the draw
# again (fences 2/3, me=0x20000000). So two of the groups now hang the pipe.
#
# But b320 also caught a bug in the measurement, which is why b321 exists.
# b320's `drained=` field waited on RBBM_STATUS bit 18 (RB). Decoding the values
# b319 and b320 actually printed:
#
#   0xc0084001 -> bits 0, 14, 19, 30, 31
#   0xc0184001 -> bits 0, 14, 19, 20, 30, 31
#   0xe0004001 -> bits 0, 14, 29, 30, 31     (2b, healthy, fences 8/8)
#
# Bit 18 is never set, so `drained=1` was a constant and measured nothing. And
# the bits that do appear cannot separate healthy from stuck either: 2b is
# healthy and carries 14/30/31. RBBM_STATUS cannot answer "did the draw
# retire".
#
# The fence could not either. A fence is CP_MEM_WRITE -- a CP-side write the CP
# may execute as soon as it has ACCEPTED CP_DRAW_INDX. So b319/b320's "fences
# 3/3" meant "queued", and `changed 0` was read off targets whose draws might
# still have been in flight.
#
# b321 puts CP_EVENT_WRITE(CACHE_FLUSH) -- event 6, one dword, the same packet
# shape as the HLSQ_FLUSH that already works -- immediately before F2. It is a
# pipeline barrier: the CP stalls until prior rendering drains, so F2 now
# reports the pipe. If a draw hangs, F2 simply never lands.
#
# What to read:
#
#   fences 3/3 changed K   the draw genuinely retired and K dwords of the
#                          target changed. If K is 0 with red -1, the pipe
#                          finished and wrote somewhere else -- a mapping or
#                          format question, not a missing register.
#   fences 2/3             F1 landed, so every register write executed; the
#                          barrier never completed, so the pipe accepted the
#                          draw and never retired it. This is now a real hang,
#                          not an artefact of an impatient fence.
#   canary MISSING         the ring broke; nothing below is measured.
#
# The rungs are b320's, unchanged, so the two boots are directly comparable:
#
#   0  + HLSQ_FLUSH before the draw
#   1  + viewport at the pixel centre
#   2  + RB_FRAME_BUFFER_DIMENSION
#   3  + SCREEN_SCISSOR + BIN_WIDTH
#   4  + VPC_ATTR/VPC_PACK + FS_IMAGE_OUTPUT
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b319}"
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
        # e000404f (write) and e00002ed (read) both clear with a bootloader
        # restart; a plain retry does not.
        fb fastboot reboot-bootloader >/dev/null 2>&1
        sleep 6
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
grep -a "GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- GPU lines from the ring ---"
grep -a "GPU8916" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
