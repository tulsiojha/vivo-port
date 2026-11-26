#!/bin/bash
# b322: SP_FS_OUTPUT_REG was 63 << 8, and fd3 writes 0.
#
# b321 settled the two questions it was built for, with the barrier fence:
#
#   canary LANDED                       the ring takes submissions, repeatably
#   steps 0-3: fences 3/3 changed 0     the draw RETIRES -- the barrier
#                                       completed, so the CP really did wait
#                                       for the pipe -- and writes nothing
#   step 4:    fences 2/3               VPC_ATTR + FS_IMAGE_OUTPUT hangs it
#
# So the pipe runs end to end, retires, and produces no pixels. The shaders are
# not the problem: the VS is `mov r0.N, c0.N; end` with c0 = (0,0,0,1) -- a
# valid point at clip origin -- and the FS is the same program with c0 =
# (1,0,0,1), pure red.
#
# Reading fd3_program.c for what it writes that we do not turned up the bug:
#
#   OUT_RING(ring, ... | A3XX_SP_FS_OUTPUT_REG_MRT(MAX2(1, nr) - 1));
#
# For one render target that is MRT(0) -- the whole register is 0. This driver
# has written 63 << 8 since 2c. 63 is not a render target count, so whatever
# field lives at bit 8 is being told 63, and a fragment output mapped to
# nowhere is precisely a draw that retires with no colour in the target.
#
# It survived because a fence cannot see it, and 2c closed on fences.
#
# b322 fixes that and collapses the ladder to three rungs, because the earlier
# ones are settled: viewport, RB_FRAME_BUFFER_DIMENSION, screen scissor,
# BIN_WIDTH and HLSQ_FLUSH are all in step 0 now, and none of them ever changed
# an outcome. What is left untested is the pair that hung in b321, now split.
#
#   0  full 2d state, SP_FS_OUTPUT_REG = 0   <- the fix
#   1  + SP_FS_IMAGE_OUTPUT (colour format)  <- was half of the hanging pair
#   2  + VPC_ATTR/VPC_PACK                   <- the other half
#
# What to read:
#
#   changed K red D at step 0   the fragment output was the whole bug. The
#                               confirmation draw then predicts dw 2015 in a
#                               second target at a different address.
#   fences 3/3 changed 0 still  the output mapping was not it, and the next
#                               question is where the RB wrote -- the target's
#                               address encoding, not another register.
#   step 1 or 2 hangs           that write is fatal on its own, and the pair
#                               that hung in b321 is now attributed.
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
