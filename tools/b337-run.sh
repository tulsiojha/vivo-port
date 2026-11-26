#!/bin/bash
# b337: fences only -- one event packet per submission.
#
# b336 asked the right question with the wrong probe. It put a CP_MEM_WRITE
# (F2) immediately behind the CACHE_FLUSH_TS control and ran step 0 with the
# draw packet removed entirely. The result named the probe, not the pipe:
#
#   step 0/3 b336: NO DRAW, structural control: idle=1 ... fences 2/4
#   step 0 ts ctrl=0x00000000 vs=0xdeadbeef ps=0xdeadbeef (fences 2/4)
#
# With no draw in the stream the control still fired and F2 still did not
# land. The CP stopped between them, so a CP_MEM_WRITE placed directly behind
# a CACHE_FLUSH_TS wedges the CP -- b330's hazard again (two adjacent event
# packets deadlock it), now with a fence instead of a second event. b336
# therefore measured its own packet order and says nothing about the pipe.
#
# b337 removes every timestamp. The stage-done events were never
# authoritative (no a3xx driver emits VS_DONE_TS/PS_DONE_TS; fd3 uses only
# CACHE_FLUSH, HLSQ_FLUSH, ZPASS_DONE), and the control's only job was to
# prove the event mechanism works, which F0/F1 already prove for what is
# left. The stream becomes:
#
#   primer, F0, state, F1, [CP_DRAW_INDX], F2, CACHE_FLUSH, F3
#
# one event packet per submission and four CP_MEM_WRITE fences. The fences are
# the entire argument, and each rung is a fact about how far the CP got:
#
#   4/4  the draw retired
#   3/4  F2 landed, F3 did not -- the CP walked past the draw and died at the
#        barrier: the pipe is holding work that never completes
#   2/4  F2 did not land -- the CP never got past CP_DRAW_INDX
#
# Step 0 is the same stream with the draw removed, so the pair (step 0, step
# 1) differs by exactly one packet. If step 0 does not reach 4/4 the structure
# is still wrong and step 1 measures nothing.
#
#   step 0   no CP_DRAW_INDX          (structure)
#   step 1   NumIndices 1             (the real draw)
#   step 2   NumIndices 0             (b335's zero-vertex draw)
#
# Fence dwords: steps 48..59 (4 each), confirmation 60..63, canary 72,
# page draw 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b337}"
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
