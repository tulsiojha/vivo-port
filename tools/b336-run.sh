#!/bin/bash
# b336: a CP-side fence between the draw and the barrier.
#
# b334 and b335 both read "fences 2/3, me=0x20000000" and I explained it as
# "the CP walked past the draw and died at the barrier". That explanation
# rested on PS_DONE_TS firing. It should not have:
#
#   grep -n "VS_DONE_TS|PS_DONE_TS|RB_DONE_TS" fd3_gmem.c fd3_draw.c a3xx_gpu.c
#   -> no hits. fd3 emits CACHE_FLUSH, HLSQ_FLUSH and ZPASS_DONE and nothing
#      else. No a3xx driver emits the stage-done events, so nothing in the
#      reference says this silicon implements them, and a silent VS_DONE_TS
#      was never evidence of anything. PS_DONE_TS writing 0 may be a real
#      dispatch or may be the CP completing the packet regardless.
#
# So b336 stops asking the pipe and asks the CP, in the one vocabulary this
# driver has already proved: CP_MEM_WRITE. F0 and F1 land on every boot.
#
#   F2  between CP_DRAW_INDX and the barrier
#   F3  behind the barrier
#
#   F2 missing    the CP never got past CP_DRAW_INDX. The draw blocks the
#                 command processor -- a different fault from "the pipe has
#                 work outstanding", and one b334 could not see.
#   F2 landed,
#   F3 missing    the CP walked past the draw and died at the barrier, so the
#                 pipe is holding work that never completes. This is b334's
#                 conclusion re-established on a mechanism that works.
#   4/4           the draw retired.
#
# Step 0 is a structural control and it exists because b330 is still live:
# CP_EVENT_WRITE is not freely repeatable (a second CACHE_FLUSH_TS does not
# write; two adjacent ones deadlock the CP). This stream now carries FOUR
# event packets. Step 0 is the identical stream with the three-dword draw
# packet left out -- so if step 0 does not reach 4/4, the deadlock is in the
# packet structure and every reading since b334 is a reading of that.
#
#   step 0   no CP_DRAW_INDX at all        (structure)
#   step 1   NumIndices 1, the real draw
#   step 2   NumIndices 0, b335's repeat
#
# b335 is settled first: both boots agreed exactly -- fences 2/3,
# me=0x20000000, ctrl=0x00000000, vs=0xdeadbeef, ps=0x00000000, changed 0.
# A zero-vertex draw wedges the pipe exactly as a one-vertex draw does, so
# vertex production is NOT the owner of the outstanding work.
#
# Fence dwords: steps 48..59 (4 each), confirmation 60..63, canary 72,
# page draw 73..76, timestamps 80/82/84.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b336}"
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
