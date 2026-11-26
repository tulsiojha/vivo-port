#!/bin/bash
# b343: the shader was being executed from physical address 0.
#
# b342 killed the sample-mask hypothesis (SAMPLE_MASK 0xffff, still 4/4 and
# changed 0 over the full 64 KiB scan), so the fragment is lost upstream of
# the RB. That leaves the SP: does the vertex shader execute at all?
#
# Reading the SP configuration against fd3 answers it, and the answer is a
# contradiction inside this file:
#
#   the comment on SP_VS_CTRL_REG0 said  "INSTRBUFFERMODE = BUFFER"
#   the code wrote                        (0U << 1)   = CACHE
#
# and adreno_common.xml:345 is explicit about the two:
#
#   BUFFER (1) => execute out of state memory
#   CACHE  (0) => use available state memory as local cache
#                 (and CACHE mode requires the CACHEINVALID flag)
#
# fd3 executes out of state memory: `vpbuffer = BUFFER` (fd3_program.c:98)
# and `OUT_RELOC(ring, vp->bo, 0, 0, 0)` into SP_VS_OBJ_START_REG
# (fd3_program.c:274), likewise for the FS at :313.
#
# This file had fd3's BUFFER-mode *offsets* -- SHADEROBJOFFSET 0 for the VS
# and 128-5 for the FS, which is exactly fd3's fsoff = 128 - fpbuffersz --
# but the CACHE mode bit, and BOTH OBJ_START registers were left at 0. So the
# SP was pointed at physical address 0 for a program that is 40 bytes long.
# Nothing faults, the draw retires, no vertex is produced, no fragment
# reaches the RB: every symptom this project has chased since 2c.
#
# b343 changes exactly that:
#
#   1. the five instructions are copied into a page the GPU can reach
#      (kIr3CopyConst is kernel text; its physical address is not nameable
#      here), at offset 0 and at (128-5)*8 = 984, which are the two offsets
#      the SP can be told to use. Both stages run the same program, so
#      covering both costs nothing.
#   2. INSTRBUFFERMODE becomes BUFFER (bit 1) in both SP ctrl registers,
#      which is what the comments already claimed.
#   3. SP_VS_OBJ_START_REG and SP_FS_OBJ_START_REG get that page's physical
#      address.
#
# The CP_LOAD_STATE uploads stay: they retire 8/8 and, in BUFFER mode, the SP
# reads the same bytes from the same place anyway.
#
# Read it as:
#
#   changed 1, red 0   the shader executes: the vertex produced a point and
#                      the RB wrote it. Everything after this is colour.
#   changed 0          the SP is not the whole story either, and the next
#                      question is whether the program bytes themselves are
#                      what the SP expects (the IR3 encoding, verified
#                      against isa/ir3-cat0.xml but never against silicon).
#
# Fence dwords: step 48..51, confirmation 52..55, canary 72, page 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b343}"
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
