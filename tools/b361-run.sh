#!/bin/bash
# b361: GRAS_SC_CONTROL -- the one register left that can route fragments away
# from the RB before it sees them.
#
# b360 ran fd3's clear-pass geometry on two boots: a 1:1 viewport with
# CLIP_DISABLE | VP_XFORM_DISABLE | PERSP_DIVISION_DISABLE, c0 = (0.5, 0.5) so
# the vertex shader's position is a window coordinate and a degenerate w
# cannot kill the primitive, a 4092 px point that covers all 4,096 pixels of
# the target, and GRAS_CL_CLIP_CNTL, RB_DEPTH_CONTROL, RB_STENCIL_CONTROL,
# RB_STENCILREFMASK and RB_Z_CLAMP written explicitly for the first time.
#
# Both runs silent, 4/4 fences, changed 0 -- on both boots.
#
# That is a fragment at window (0.5, 0.5), clipping off, the divide off, depth
# and stencil explicitly off, a point covering the entire target, and a target
# the GPU demonstrably writes. Nothing. So the RB is not discarding fragments:
# it is not being handed any.
#
# One register is left that can route them away before the RB:
#
#   GRAS_SC_CONTROL (0x2072)
#     RENDER_MODE   bits 4..7    RB_RENDERING_PASS(0) / RB_TILING_PASS(1)
#                                / RB_RESOLVE_PASS(2)   (adreno_common.xml:327)
#     MSAA_SAMPLES  bits 8..11
#     RASTER_MODE   bits 12..15
#
# fd3 writes it on every batch (fd3_emit.c:850 RENDERING_PASS | MSAA_ONE |
# RASTER_MODE 0, and again either side of its binning pass at fd3_gmem.c:645
# and :893). The C3 stream has never written it, so every draw this project has
# submitted ran on the hardware's reset value of RENDER_MODE. If that value is
# RB_TILING_PASS, GRAS hands fragments to a binning path that was never set up,
# no bin data exists, and the render target is never written -- while the draw
# retires, the pipe executes every vertex and every fence lands.
#
#   run 0  + GRAS_SC_CONTROL = 0                 one register, three dwords
#   run 1  + the rest of fd3_emit_restore's unwritten set (nine registers)
#
# Read it as:
#
#   run 0 red    GRAS_SC_CONTROL was it. Every `changed 0` since b319 is
#                explained, and the next boot is cleanup: fold the clear-pass
#                geometry back to the b325 viewport and re-verify.
#   run 1 red    one of the nine in the group. Small enough to split once.
#   both silent  the fragment dies before GRAS. PA/SU primitive setup is the
#                only block left, and the one this file has never re-read.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b361}"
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

echo "    --- b361 runs and target scans, live ---"
grep -a "b361\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- b361 runs and target scans, from the ring ---"
grep -a "b361\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
