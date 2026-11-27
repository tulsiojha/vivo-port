#!/bin/bash
# b362: fd3's immediate-mode rectlist -- the one draw in the reference that
# needs no vertex shader.
#
# b361 closed the last fragment-side register on two agreeing boots:
# GRAS_SC_CONTROL and the nine-register group are neutral, 4/4 fences, me=0.
# And the timing says where the work stops -- 65,536 points of 4092 px is
# 268 million fragments, which cannot cost the 131,229 ticks b357 measured
# (6.7 M ticks at any plausible fill rate, 51x the whole submission). The
# vertex shader runs once per vertex; nothing downstream of it ever fires.
#
# Every experiment so far used the VS to place the vertex, so "the position
# the VS produces is never handed on" and "this pipe cannot produce a
# fragment at all" predict the same changed 0. fd3 has a draw that removes
# the VS entirely (fd3_gmem.c:283-291, the clear it uses to write memory):
#
#     CP_DRAW_INDX_2 (0x36), payload [viz, initiator, NumIndices, 2, 1]
#     DRAW(DI_PT_RECTLIST, DI_SRC_SEL_IMMEDIATE, INDEX_SIZE_32_BIT,
#          IGNORE_VISIBILITY, 0) = 8|1<<6|1<<11|1<<14 = 0x4848
#
# with VFD_INDEX_MIN 0 / VFD_INDEX_MAX 2 (the indices really are 2 and 1),
# a 1:1 viewport and GRAS_CL_CLIP_CNTL 0x003b0000 -- all already in the
# stream except the index bound.
#
#   run 0  fd3's exact clear: indices (2,1), scissor TL(0,1) BR(0,1)
#          predicts dword 64
#   run 1  scaled to the target: indices (64,64), full scissor
#          predicts dwords 0..4095
#
# Read it as:
#
#   run 0 red    the GRAS-to-memory fragment path is sound and the fault is
#                the VS/VPC position handoff -- a far smaller question than
#                the one this file has been asking since b319.
#   run 1 red    the same conclusion, without depending on my reading of the
#                immediate rectangle's units.
#   both silent  nothing this driver can submit produces a fragment. The next
#                instrument is the RB's own copy engine (RB_COPY_CONTROL,
#                0x20ec), which writes memory with no GRAS involvement.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b362}"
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

echo "    --- b362 runs and target scans, live ---"
grep -a "b362\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- b362 runs and target scans, from the ring ---"
grep -a "b362\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
