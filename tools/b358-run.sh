#!/bin/bash
# b358: RB_MRT[0].CONTROL.ROP_CODE -- 0 is CLEAR, not COPY, and every draw this
# driver has ever submitted has been told to ignore its fragment's colour.
#
# b355 delivered CP_ME_INIT as the first entry of stage C3's indirect buffer and
# the pipe unblocked: 2b 8/8, 2c 4/4, canary landed, both draws 4/4, page draw
# 4/4 -- the whole ladder green in one boot. The target still did not change.
#
# b356 timed F3-F2 at 1/1,024/65,536 vertices with the CACHE_FLUSH as the only
# barrier: 27/30/29 ticks, flat. A null result -- fd3_emit.h:94 shows fd3 puts
# `fd_wfi` BEFORE the flush, so the flush never waited for the pipe.
#
# b357 added CP_WAIT_FOR_IDLE between the draw and the flush, and the vertex
# path became measurable for the first time:
#
#   run 0 (1 vertices):     f3-f2 =  229 /  235 ticks
#   run 1 (1024 vertices):  f3-f2 = 2204 / 2206 ticks
#   run 2 (65536 vertices): f3-f2 = 131229 / 131231 ticks
#
# two boots agreeing to within 2 ticks, ~2.0 ticks per vertex, and 65,536
# vertices costing 570x what one costs. The pipe executes the vertices. The
# fragment is therefore lost downstream, in the RB -- which is the only place
# left, and it makes every `changed 0` since b319 readable again.
#
# Reading the RB_MRT registers field by field against adreno_common.xml turned
# up one wrong field, and it is the write path itself:
#
#   <value name="ROP_CLEAR" value="0"/>
#   <value name="ROP_COPY"  value="12"/>
#
# RB_MRT[0].CONTROL.ROP_CODE (bits 8..11) was 0 -- ROP_CLEAR -- under a comment
# that said "ROP_CODE 0 = copy". fd3 uses ROP_COPY for a rendering pass
# (fd3_gmem.c:579, fd3_emit.c:761) and ROP_CLEAR only for its clear pass
# (fd3_gmem.c:864). So for every draw since 2c the RB has been instructed to
# write zero and ignore the fragment's colour.
#
# That defect alone cannot explain `changed 0` -- ROP_CLEAR still writes, and a
# target receiving fragments would have shown zeros -- but it has to be right
# before any target result can be read, and it is the first wrong field found in
# the block that is now the only remaining suspect.
#
# Read it as:
#
#   target changes         fragments reach the RB. The write path is open and
#                          the remaining question is what colour arrives (the
#                          scan reports the first changed dword and its value).
#   target still 0         the fragment dies before the RB even with a correct
#                          ROP. The next suspects are the rasterisation gates --
#                          GRAS_CL_VPORT/scissor/point size -- and the FS output
#                          mapping, in that order.
#
# The three-count cost measurement is kept: it costs nothing and it re-proves
# the vertex path in the same boot.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b358}"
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

echo "    --- me_init, 2b, drain probe seen live ---"
grep -a "b358\|C3: IB 0x\|C3S: rewind\|C3D: 2b\|C3Y: 2c" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- me_init, 2b, drain probe from the ring ---"
grep -a "b358\|C3: IB 0x\|C3S: rewind\|C3D: 2b\|C3Y: 2c" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
