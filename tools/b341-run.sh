#!/bin/bash
# b341: SP_VS_PARAM_REG.PSIZEREGID -- the point size was reading r0.x.
#
# b337 and b340 together isolated the fault precisely:
#
#   the draw retires        4/4 fences, me=0, state field-for-field = fd3
#   the RB writes nothing   even in the status page, which every fence proves
#                           the GPU can write
#
# So no fragment reaches the RB. The vertex is not the problem on paper:
# kVsConst = (-0.96875, -0.96875, 0, 1), four mov + end, viewport 31.5/32, so
# pixel (0,62) inside a 64x64 target with culling off.
#
# The remaining config that can silently discard the primitive is
# SP_VS_PARAM_REG, and it is the b333 mistake again -- a regid field left at 0
# where the reference puts the invalid sentinel:
#
#   POSREGID   0:7    = 0     right: the shader writes r0 as its position
#   PSIZEREGID 8:15   = 0     WRONG: 0 is regid(0,0) = r0.x, not "none"
#
# fd3 sets PSIZEREGID to ir3_find_output_regid(vp, VARYING_SLOT_PSIZ)
# (fd3_program.c:149), which is regid(63,0) = 0xFC when the vertex shader does
# not write gl_PointSize. Ours does not. So the hardware was told the point
# size lives in r0.x -- the clip position's x, -0.96875.
#
# A negative point size covers nothing. The draw retires, no fault is raised,
# and the target is untouched: every symptom, from 2c to now.
#
# b341 sends 0xFC and changes nothing else. The page draw is still the only
# submission, so the measurement is one clean draw into memory the GPU is
# proved to write.
#
#   a pixel appears   PSIZEREGID was the fault
#   still nothing     the point size is not it, and the VS/FS dispatch itself
#                     is where to look next
#
# Fence dwords: canary 72, page 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b341}"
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
