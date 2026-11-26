#!/bin/bash
# b323: the point was clamped to sub-pixel, and a draw into the status page.
#
# b322 is confirmed on two boots: SP_FS_OUTPUT_REG = 0 changes nothing, and
# SP_FS_IMAGE_OUTPUT alone and VPC_ATTR/VPC_PACK alone each retire 3/3. So the
# pipe takes every register group we can name, retires the draw, and writes
# nothing -- four 64 KiB pattern-filled targets, untouched.
#
# Reading fd3_emit.c's restore block for the state we never re-checked turned
# up the bug, and it is a constant:
#
#     GRAS_SU_POINT_MINMAX = 0xffc00010    (fd3_emit.c:929)
#     GRAS_SU_POINT_SIZE   = 0x00000008    (fd3_emit.c:930)
#
# This driver wrote { 0x00100010, 0x00000010 } at 0x2068 since 2d. MINMAX
# carries the MINIMUM point size in the low half and the MAXIMUM in the high
# half. fd3's maximum is 0xffc0 -- enormous. Ours was 0x0010, the same tiny
# number as the minimum, so every point was clamped to a sub-pixel size.
#
# A point clamped below one pixel covers nothing, and that is not an error
# condition: no fault, no hang, the draw retires, the pipe goes idle, and the
# target is untouched. It is precisely the signature that four ladders of
# register groups have been staring at. The 0x10 in the low half reads as
# "16" and looks harmless; the number that mattered was the high half.
#
# The vertex also moved: kVsConst is now (-31/32, -31/32, 0, 1) instead of
# (0,0,0,1), so the point lands on pixel (0,0) -- dw 0 of the target -- instead
# of pixel (31,31).
#
# What to read, in order:
#
#   C3Y: FIRST PIXEL at step 0 -- full 2d state, SP_FS_OUTPUT_REG=0
#       The point size was the whole thing. The confirmation draw then repeats
#       it into a second target at a different address, predicting dw 0.
#
#   C3Y: PAGE CONFIRMED -- the RB writes at BUF_BASE, raw
#       The ladder missed but the status page did not. The pipe was always
#       writing; the allocation or the scan was wrong.
#
#   C3Y: the page draw changed nothing either
#       Four 64 KiB targets and the status page all untouched. The fragment
#       never reaches the RB, and the next question is the vertex path -- the
#       shader's inputs and how the vertex is routed -- not another register.
#
# The page draw is the new instrument and it is worth understanding: it renders
# into the 4 KiB status page, the one region this driver has *proved* the GPU
# writes (every fence lands there, exactly where asked). If BUF_BASE were being
# read as the XML's (addr>>5)<<4 instead of a raw address, the write would land
# at half the address -- nowhere near the 64 KiB allocation, and unreachable by
# any scan. The status page puts the question somewhere we can hear the answer.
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
