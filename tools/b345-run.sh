#!/bin/bash
# b345: fd3's restore set -- five non-zero values this driver never wrote.
#
# b343 left the driver with a submission that retires 4/4 on both boots and
# writes nothing. b344 asked whether HLSQ/SP state survives a submission
# boundary (binding the program inside the drawing submission) and boot 1
# returned fences 2/4, which is a change with one variable moved but is
# confounded: between F1 and F2 sit the bind, the HLSQ flush, the wait and
# the draw, and a stall at any of them loses F2 identically.
#
# So b345 gates that off (A306_D4_BIND_IN_DRAW 0) and keeps b343's
# well-measured submission as the control. One variable moves.
#
# Reading fd3_emit_restore() (fd3_emit.c:900-1010) end to end for the first
# time is what produced it. Nine items in that function appear nowhere in
# OP2GPU8916.cpp. Four are zero or the reset value and are excluded on
# inspection:
#
#   GRAS_SC_CONTROL      0x2072  RENDER_MODE(RB_RENDERING_PASS=0) |
#                                MSAA_SAMPLES(MSAA_ONE=0) | RASTER_MODE(0) = 0
#   GRAS_CL_GB_CLIP_ADJ  0x2044  HORZ(0) | VERT(0)                       = 0
#   HLSQ_CONST_VS/FS_PRESV_RANGE
#                        0x2206  STARTENTRY(0) | ENDENTRY(0)             = 0
#
# Five are not, and have never been written here:
#
#   0x0c81 GRAS_TSE_DEBUG_ECO = 1     TSE is the triangle setup engine, the
#                                     value is a workaround, and the a3xx
#                                     XML documents none of it
#   0x0ee0 UNKNOWN_0EE0       = 3
#   0x0e43 UNKNOWN_0E43       = 1
#   0x0f03 UNKNOWN_0F03       = 1
#   0x0c3d UNKNOWN_0C3D       = 1
#
# plus two more from the same function: SP_VS/FS_PVT_MEM dword 0 =
# 0x08000001 (we wrote 0), and CP_INVALIDATE_STATE (pkt 0x3b) with payload
# 0x7fff, which fd3 emits after a WFI and before any state -- so it goes
# first here. The WFI is not copied: it is a drain, not a configuration, and
# this stream already has one before the draw.
#
# The whole group is emitted after F0 and before the state groups, so F0
# still answers "did the submission execute" and F1 still answers "did the
# state retire" -- the restore set is inside the F1 window, not outside it.
#
# Read it as:
#
#   changed 1, red 0   the rasterizer was never enabled. GRAS_TSE_DEBUG_ECO
#                      or one of the 0x0e/0x0f unknowns is an enable, not a
#                      workaround, and every "the draw retires and nothing
#                      happens" since 2c was taken with the pipe
#                      half-initialised.
#   changed 0          the restore set is excluded as a class, and the fault
#                      is inside the groups already compared -- a much
#                      smaller place than it was.
#   fences 2/4         the restore set itself stops the CP, and the bisect
#                      inside it is one register at a time.
#
# Fence dwords: step 48..51, confirmation 52..55, canary 72, page 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b345}"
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
