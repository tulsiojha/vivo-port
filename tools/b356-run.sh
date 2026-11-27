#!/bin/bash
# b356: draw cost as a work probe -- 1 / 1,024 / 65,536 vertices, identical
# state, NumIndices the only variable.
#
# b355 delivered CP_ME_INIT as the first entry of stage C3's indirect buffer
# (zero ring cost) and it EXECUTED. For the first time in this project the
# drain probe landed 4/4 on both boots: with the ME initialised the pipe no
# longer holds the first draw, and the whole ladder runs green in one boot --
# 2b 8/8, 2c 4/4 groups, canary LANDED, both draws 4/4, page draw 4/4.
#
# The draw still writes nothing: `changed 0` on both 64 KiB targets and on the
# status page used as a target. But that is now a statement about the fragment
# path rather than an artefact of a wedged CP, and every `changed 0` before
# b355 was downstream of a hung pipe -- unmeasured, not falsified.
#
# The RBBM busy bits cannot answer "did the pipe see it" (b346: inert on a306,
# re-confirmed in b355 with 400 samples while the fence was out). So the
# instrument is cost. b349 measured the CP-side cost of an accepted draw at
# ~30 ticks (f3-f2) and stable across boots. A rasterised draw cannot cost the
# same as a dropped one: 65,536 points is 65,536 primitive-assembly and
# rasterisation steps even when they all fetch the same vertex (FETCHSIZE 0,
# BUFSTRIDE 0 -- b349's memory-safety argument, and why the large count is safe).
#
# Three submissions, ascending so a wedge at the largest cannot contaminate the
# two before it. `step` is 0 for all three because it also selects
# GRAS_SU_POINT_SIZE (step 2 gets 0.5 px, the rest 1.0 px) -- identical state,
# NumIndices the only variable.
#
# Read it as:
#
#   f3-f2 flat at ~30 ticks at 1 / 1,024 / 65,536
#       the draw is discarded before the pipe. The front end never sees it and
#       the question is PC/VFD/VSC dispatch, not the RB.
#   f3-f2 growing with the vertex count
#       the pipe rasterises. The vertex path is alive, the fault is downstream
#       in the RB, and every `changed 0` since b319 becomes readable again.
#   run 2 missing / rptr == wptr
#       the 65,536-vertex draw wedged the CP. Runs 0 and 1 still stand.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b356}"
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

echo "    --- me_init, 2b, drain probe seen live ---"
grep -a "b356\|C3: IB 0x\|C3S: rewind\|C3D: 2b\|C3Y: 2c" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- me_init, 2b, drain probe from the ring ---"
grep -a "b356\|C3: IB 0x\|C3S: rewind\|C3D: 2b\|C3Y: 2c" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
