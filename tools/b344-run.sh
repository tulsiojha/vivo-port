#!/bin/bash
# b344: the program, in the same submission as the draw.
#
# b343 removed the last internal contradiction in this file -- the SP was in
# CACHE mode with both SP_*_OBJ_START_REG at 0, i.e. fetching instructions
# from physical address 0 -- and the answer was still `fences 4/4`,
# `me=0x00000000`, `changed 0`, `red -1`. The draw retires; nothing reaches
# the RB. So the fault is not a wrong field value. It is a wrong *shape*.
#
# There is exactly one structural difference left between this driver and
# fd3, and it has never been tested:
#
#   fd3 emits program, constants, state and draw into ONE ring, ONE batch
#   (fd3_program.c:274/313 write SP_VS/FS_OBJ_START into the same `ring`
#   the CP_DRAW_INDX goes into, in fd3_draw.c).
#
#   2b here uploads the program in a different submission from every draw,
#   and the SP_*_CTRL_REG0/OBJ_START writes live in that earlier submission
#   too. Every draw since 2c has therefore relied on HLSQ and SP state
#   *persisting* across submissions and across a CP idle boundary.
#
# That persistence is an assumption, not a measurement, and it is the one
# assumption every negative result so far shares. b344 stops assuming it.
#
# op2_c3_shader_bind() emits, immediately before the HLSQ flush and the
# CP_DRAW_INDX:
#
#   SP_VS_CTRL_REG0 / SP_VS_CTRL_REG1 / SP_VS_PARAM_REG
#   CP_LOAD_STATE(VS shader, 5 instructions, direct)
#   CP_LOAD_STATE(VS constants, 8 floats, direct)
#   SP_FS_CTRL_REG0 / SP_FS_CTRL_REG1
#   CP_LOAD_STATE(FS shader, 5 instructions, direct)
#   CP_LOAD_STATE(FS constants, 8 floats, direct)
#   SP_VS_OBJ_START_REG / SP_FS_OBJ_START_REG = the shader page (b343)
#
# The 2b upload stays where it is, so if this boot differs from b343 the
# only variable is *when* the program arrives.
#
# Read it as:
#
#   changed 1, red 0   the state was not persisting across submissions. The
#                      shader now runs and the whole bring-up reduces to
#                      colour and format.
#   changed 0          the SP has its program, its constants, its control
#                      registers and its object address inside the drawing
#                      submission, exactly as fd3 does, and still produces
#                      no fragment. At that point the SP/CP path is excluded
#                      end to end and the question moves to whether the
#                      vertex is even fetched: VFD's const-fill, the
#                      VPC_ATTR threading, and DI_PT_POINTLIST = 9 with
#                      NumIndices = 1.
#
# Fence dwords: step 48..51, confirmation 52..55, canary 72, page 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b344}"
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
