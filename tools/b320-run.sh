#!/bin/bash
# b320: the ladder reordered around what b319 actually found.
#
# b319 CLOSED the ring question -- the canary landed (primer + 1 fence at 93,
# rptr 93->98, wptr=98), so appending at CP_RB_WPTR works and the last three
# boots were the ring, not the pipe. It then produced two results:
#
#   1. steps 0-3 retired their draw fences 3/3 with the stream fully consumed,
#      changed 0 in the target, and left RBBM_STATUS with the RB still busy.
#      A fence after CP_DRAW_INDX proves the CP ACCEPTED the draw, not that the
#      pipe finished it -- so those four steps are four draws queued into a
#      pipe that never drained.
#   2. writing 0 to PC_PRIM_VTX_CNTL (0x21ec) hung the pipe outright
#      (fences 2/3, ME_CNTL bit 29 BUSY), where 2c's 9 retired. The register
#      is load-bearing and 9 is the value that works, so it is no longer
#      written at all.
#
# So b320 moves HLSQ_FLUSH to step 0 -- fd3 emits it before every draw and
# without it the SP never sees the shader 2b loaded, which is exactly a pipe
# that waits forever -- and drops 0x21ec. b319's steps 0-3 are the control for
# it, already measured. Five rungs:
#
#   0  + HLSQ_FLUSH before the draw        <- the leading suspect
#   1  + viewport at the pixel centre
#   2  + RB_FRAME_BUFFER_DIMENSION
#   3  + SCREEN_SCISSOR + BIN_WIDTH
#   4  + VPC_ATTR/VPC_PACK + FS IMAGE_OUTPUT
#
# And every step now waits for the PIPE, not just the CP: `drained=D` reads
# RBBM_STATUS bit 18 (RB busy) and gives it 200 ms. D=1 means the RB went idle
# and `changed K` is real evidence; D=0 means the draw is still queued, the
# target says nothing, and the ladder stops instead of measuring a stuck pipe.
#
# The three outcomes:
#
#   canary MISSING          the ring broke again; nothing below is measured.
#   step 0 has a pixel      the flush was the whole answer -- the pipe had the
#                           state all along and could not see it.
#   drained=0 at any step   that step's draw is stuck in the pipe. If it is
#                           step 0 the flush did not fix it, and the next
#                           question is the shader upload itself, not another
#                           register.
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
