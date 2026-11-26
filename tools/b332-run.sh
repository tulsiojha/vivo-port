#!/bin/bash
# b332: VFD_INDEX_MAX was the first register that changed the pipe's behaviour.
#
# b331 changed one value -- VFD_INDEX_MAX, the index bound the VFD/PC sizes its
# fetch from -- and the pipe's terminal state changed with it:
#
#   MAX = ~0  (fd3's unknown-bounds fallback)  draw retires, nothing drawn
#                                              (b329: fences 3/3, me=0)
#   MAX = 0   (true bounds of a 1-vertex draw) pipe takes the work and never
#                                              finishes (b331: fences 2/3,
#                                              me=0x20000000 BUSY, and the
#                                              page draw could not even be
#                                              submitted: idle=0, fences 0/3)
#
# Identical in both boots. That is the first causal link this line of work has
# established: the PC does consume VFD_INDEX_MAX and does act on the draw. The
# draw is not being ignored -- it is getting stuck.
#
# Note for the record: 2c's G3 group already wrote VFD_INDEX_MAX = 0, and
# b325's VFD group overwrote it with ~0. So ~0 is only a b325+ property, and
# b316-b324 effectively ran with 0.
#
# So the thing that never finishes is in the vertex path, and the next candidate
# is the other half of what we tell the VPC about this shader:
#
#   PC_PRIM_VTX_CNTL.STRIDE_IN_VPC  (0x21ec bits 0:4)
#
# 2c sends 9 with a comment claiming it is PRIMTYPE. There is no PRIMTYPE field
# in that register, so 9 is STRIDE_IN_VPC = 9: "this vertex shader hands the VPC
# nine vec4s of varyings". Our shader's only output is r0 (HPOS); it writes no
# varyings at all. fd3_emit.c:653 derives the field from the FRAGMENT shader's
# inputs -- align(fp->total_in, 4) / 4 -- which is 0 for a shader pair with no
# varyings, and fd3_rasterizer.c:78 adds POLYMODE_FRONT/BACK_PTYPE(PC_DRAW_
# TRIANGLES = 2) at bits 5:7 and 8:10. So the reference value is 0x240, and it
# has never been sent.
#
# b332 sends 0x21ec = 0x240 (stride 0, polymode triangles), keeps MAX = 0 so the
# pipe is engaged, and keeps exactly one flush event per submission.
#
# Read it as:
#
#   pipe finishes, VS fires, pixel appears   the VPC was waiting for nine
#                                           varyings that never arrive. 2e is
#                                           then a state bug, and this is it.
#   pipe finishes, VS silent                the stride was not the hang, but the
#                                           pipe is no longer wedged -- progress,
#                                           and the next suspect is the VFD
#                                           fetch/decode pair.
#   pipe still wedged (2/3, me=BUSY)        the hang is upstream of the VPC, in
#                                           the fetch or the SP dispatch itself.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b332}"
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
