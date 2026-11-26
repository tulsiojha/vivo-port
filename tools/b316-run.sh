#!/bin/bash
# b316: C3 step 2e -- the sysmem draw as a seven-step ladder.
#
# 2d (b315) asked the pipe to produce a pixel and looked for it, which can only
# answer yes or "something is missing". The ladder keeps the measurement and
# removes the ambiguity: seven draws in one boot, one register group apart, each
# read back before the next is built. The first draw that leaves a pixel names
# the group.
#
# op2_gpu=6143 = 4095 (everything through 2c) + 4096 (this step) - 2048 (2d).
# 2d is deliberately NOT enabled: its stream is this ladder's step 0, and a
# wedge in 2d would eat the ladder that explains it.
#
# What to read, in this order:
#
#   C3Y: ladder: 7 steps, targets 0x........ + 64 KiB each, predicted pixel dw 2015
#   C3Y: step 0/7 b315 verbatim: fences 2/2 changed N red D rptr=..
#   C3Y: step 1/7 + viewport at the pixel centre: ...
#   ...
#   C3Y: FIRST PIXEL at step N -- <what it adds>
#   C3Y: confirm (step N at 0x........): ... predicted 2015
#   C3Y: CONFIRMED -- ...
#
# The six outcomes, and what each one means:
#
#   step 0 has a pixel
#       b315 was already right; the rest of the ladder is confirmation and the
#       driver contract is 2d's state unchanged. The confirmation draw then
#       adds only the viewport fix and must land at dw 2015.
#
#   first pixel at step 1
#       The pipe rendered all along and the pixel landed on a corner: 32.0 is
#       not a pixel centre, so 2d's "dw 2080" was a coin flip between four
#       offsets. Nothing was missing; the prediction was.
#
#   first pixel at step 2
#       RB_FRAME_BUFFER_DIMENSION. The RB derives its tile walk from the target
#       size and a zero-sized framebuffer renders nothing -- silently.
#
#   first pixel at step 3
#       GRAS_SC_SCREEN_SCISSOR and/or RB_RENDER_CONTROL.BIN_WIDTH. 2c wrote the
#       *window* scissor; the screen scissor was left at reset, which is a 1x1
#       box at the origin. A point at (31,31) is outside it.
#
#   first pixel at step 4
#       PC_PRIM_VTX_CNTL.STRIDE_IN_VPC. 2c wrote 9 (POINTLIST) into a register
#       that has no primtype field: the low five bits are the varying stride, so
#       VPC was told the varyings are 9 dwords apart when there are none.
#
#   first pixel at step 5 or 6
#       VPC had no threads per vertex (VPC_ATTR), the FS output had no format
#       (SP_FS_IMAGE_OUTPUT), or HLSQ state was not visible to the SP until
#       HLSQ_FLUSH -- the one packet fd3 emits before every draw that we never
#       have. Step 6 is last because it is the only one that can wedge.
#
#   no step has a pixel
#       The ladder rules out all six register groups. What is left is the
#       shader itself (2b's upload), the target's format, or the draw packet.
#       The next experiment is not another register.
#
#   a step stops the CP (fences 1/2 or 0/2)
#       That step's group is not merely missing, it is fatal -- and every step
#       below it has already been read back and logged, which is the whole
#       reason each one is measured before the next is built.
#
# Flash verification matters: a failed flash that is not retried leaves boot 2
# replaying the previous boot's ramoops ring, which reads like a result. So a
# failed flash is retried, and a boot whose flash failed is not captured.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b316}"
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
