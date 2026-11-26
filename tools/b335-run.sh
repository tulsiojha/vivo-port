#!/bin/bash
# b335: NumIndices = 0 -- the control for the hang itself.
#
# b334 added CP_WAIT_FOR_IDLE before the draw and the pipe was still wedged:
# fences 2/3, me=0x20000000, both boots. But that boot's own output says
# something more useful than "still stuck":
#
#   step 0 ts ctrl=0x00000000 vs=0xdeadbeef ps=0x00000000 (fences 2/3)
#
# The control fired (it is before the draw) AND PS_DONE_TS fired (it is after
# the draw). So the CP is not stuck at CP_DRAW_INDX -- it walks past the draw,
# past both timestamp events, and dies at the CACHE_FLUSH barrier behind them.
# It is waiting for the pipe to go idle, and the pipe has work that never
# completes.
#
# So the question is who owns that work. A draw that asks for no vertex
# separates the two answers in one boot:
#
#   NumIndices 0 retires cleanly   the outstanding work is vertex production.
#                                 The VFD is being asked for a vertex it cannot
#                                 produce, and the fetch descriptor is the thing
#                                 to fix.
#   NumIndices 0 also wedges       vertex production is not the owner. The draw
#                                 path itself leaves work outstanding, and the
#                                 next suspect is the VFD fetch the zero-vertex
#                                 draw still issues, not the vertex.
#
# Everything else is unchanged from b334: VFD_INDEX_MAX 0, PC_PRIM_VTX_CNTL
# 0x240, the corrected sysval regids, one flush, the drain point.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b335}"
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
