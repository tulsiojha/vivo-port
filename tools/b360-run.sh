#!/bin/bash
# b360: the clear-pass geometry -- disable the viewport transform and the
# perspective divide, so a degenerate w cannot kill the primitive.
#
# b359 ran three submissions in one boot, on two boots that agreed to 2 ticks:
#
#   run 0  BUF_BASE packed, (addr>>5)<<4       changed 0
#   run 1  BUF_BASE raw (control)              changed 0
#   run 2  raw + window scissor + regid        changed 0
#          sentinels + a 4092 px point
#   page   status page, raw                    changed 0
#
# Four hypotheses gone at once. The address is not the fault (if the field
# were packed, run 0 would have been the first write to a target this project
# has ever seen). The window scissor is not what clips the fragment. The two
# regid sentinels are not what discards it. And coverage is not what it
# lacked: a 4092 px point at the centre of pixel 0 covers all 4,096 pixels of
# a 64x64 target, and the target still did not change.
#
# That leaves exactly two possibilities, and they are different bugs: no
# fragment is ever produced, or the RB discards every fragment it is handed.
#
# fd3's clear pass is the one draw in fd3 that cannot depend on a vertex
# shader -- a RECTLIST with immediate vertices -- and it configures the front
# end to stop transforming anything (fd3_gmem.c:264-281):
#
#   GRAS_CL_VPORT_XOFFSET 0.0f, XSCALE 1.0f, likewise Y and Z
#   GRAS_CL_CLIP_CNTL = CLIP_DISABLE | ZFAR_CLIP_DISABLE |
#                       VP_CLIP_CODE_IGNORE | VP_XFORM_DISABLE |
#                       PERSP_DIVISION_DISABLE        = 0x003b0000
#
# GRAS_CL_CLIP_CNTL had never been written by this driver at all, and neither
# had RB_DEPTH_CONTROL, RB_STENCIL_CONTROL, RB_STENCILREFMASK or RB_Z_CLAMP --
# all five are written by fd3 on every batch. A reset value with Z_TEST_ENABLE
# set and ZFUNC NEVER, or a stencil FUNC of NEVER, kills every fragment at the
# RB while the draw retires and the pipe still runs the vertices.
#
# c0 moves from (-0.96875, -0.96875) to (0.5, 0.5). That is not a second
# variable: 0.5 is the centre of pixel 0 through a 1:1 viewport, which is the
# same pixel -0.96875 produced through the 31.5/32 transform. Through the old
# viewport 0.5 lands on pixel 47, still inside the target.
#
#   run 0  1:1 viewport, clip off, 4092 px point   the question
#   run 1  31.5/32 viewport, clip on, 1.0 px       the control, same boot
#
# Read it as:
#
#   run 0 fills the target   the rasteriser and the RB accept fragments. The
#                            fault was upstream in the transform or the
#                            divide -- c0, the constant file, or the viewport.
#   both silent              a fragment at window (0.5,0.5) with clipping off,
#                            depth and stencil explicitly off, a 4092 px point
#                            and a valid target writes nothing. The RB is not
#                            receiving fragments, and the subject becomes
#                            PA/SU primitive setup, not the shader.
#   run 1 red                the control is not a control, and the old
#                            geometry worked all along.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b360}"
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

echo "    --- b360 runs and target scans, live ---"
grep -a "b360\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- b360 runs and target scans, from the ring ---"
grep -a "b360\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
