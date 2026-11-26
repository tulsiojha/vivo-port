#!/bin/bash
# b331: the VFD index bounds -- the one variable the reference actually sets
# differently from us.
#
# b329/b330 established two things worth more than the rest of the ladder:
#
#   1. The 4-dword CP_EVENT_WRITE with TIMESTAMP set DOES write on this part
#      (b329: dw80 = 0x00000000, three samples). Three dwords with bit 30 clear
#      never did. That was b327/b328's defect and it is now closed.
#   2. It is single-shot. b330's two ADJACENT controls produced a deadlock in
#      both boots: the second did not write and the stream did not finish
#      (fences 2/3, me=0x20000000 BUSY). So one flush event per submission, and
#      only read post-draw dwords when the fences come back 3/3.
#
# Which leaves b329's verdict standing: control fires, PS_DONE_TS fires,
# VS_DONE_TS never does. VS must precede PS, so the vertex stage is never
# dispatched -- the draw is accepted by the CP and never reaches the SP.
#
# So the question is what the PC dispatches on. This boot changes exactly one
# thing: VFD_INDEX_MIN/MAX.
#
#   fd3_draw.c:88  VFD_INDEX_MAX = index_bounds_valid ? max_index : ~0
#
# We have sent ~0 on every boot since 2d. That is freedreno's "I don't know the
# bounds" fallback, and for a one-vertex auto-indexed draw the true bounds are
# (0, 0). If the VFD/PC sizes the fetch from MAX, ~0 means it is chasing an index
# range of four billion and never reaches the vertex shader -- which is exactly a
# silent VS_DONE with a clean fence.
#
# The ladder finally differs per rung, in something the reference distinguishes:
#
#   step 0  VFD_INDEX_MAX = 0    true bounds
#   step 1  VFD_INDEX_MAX = ~0   the old value, in-boot control
#   step 2  VFD_INDEX_MAX = 0    true bounds, repeat
#
# Read it as:
#
#   step 0 VS fires, step 1 VS silent   the bounds were the blocker. This is the
#                                       first rung contrast in this project that
#                                       means something.
#   step 0 and 2 agree, both silent     the bounds are not it; the PC is not
#                                       dispatching for some other reason.
#   rungs disagree with no pattern      the ladder is still not trustworthy, and
#                                       the per-boot submit path is the problem
#                                       to solve before anything else.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b331}"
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
