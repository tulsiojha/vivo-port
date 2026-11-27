#!/bin/bash
# b349: fence latency -- does the pipe execute the vertices?
#
# b346 measured the four RBBM_STATUS pipe bits (VBIF/TSE/RAS/RB) from the CPU
# across 120,000 samples during a draw and got zero, while the CP's own busy
# bits asserted. That is either "the pipe never runs" or "those bits are inert
# on a306", and b347/b348 failed to calibrate them: a stream of ~3,000
# consecutive CP_MEM_WRITEs wedges the ME at fetch (rptr 93 -> 128, wrote
# 0/1024, me=0x20000000 BUSY), reproducibly, in bounds and out.
#
# So the calibration is out of the boot path (A306_D4_RUN_CALIB 0) -- and it
# has to be, because it runs *before* the canary and on the b348 boots it
# wedged the CP, which made the canary report a dead ring that was not dead.
#
# b349 asks the same question with an instrument that adds nothing to the
# stream: it times the four fences that are already there.
#
#   t(F1)  the state group retired
#   t(F2)  the CP accepted CP_DRAW_INDX
#   t(F3)  CP_EVENT_CACHE_FLUSH behind the draw completed
#
# CP_EVENT_CACHE_FLUSH waits for the pipe to drain, so t(F3)-t(F2) is the time
# the barrier spent waiting for the pipe -- the one quantity in this driver
# that grows with the vertex count without the CP doing more work, because the
# draw packet is three dwords either way.
#
# Three submissions of the same stream, same state, same target, one argument
# different (NumIndices): 1, 65536, 1. The third is the control for drift.
# 65,536 vertices is memory-safe: the VFD descriptor is fd3's no-VBO const-fill
# (FETCHSIZE 0, BUFSTRIDE 0, fd3_emit.c:449-454), so every vertex reads the
# same single dword and no address advances.
#
# Read it as:
#
#   f3-f2 large at run 1, small at run 0   the pipe drains 65,536 vertices
#       and is executing them. b346's zero is a blind instrument; the fault
#       is downstream, in the RB's write configuration.
#   f3-f2 the same at runs 0 and 1         the barrier does not wait for the
#       pipe, so the draw is either never seen or discarded in zero time.
#       b346 is confirmed by a second, independent method and the vertex path
#       is where to look.
#   run 1 not 4/4                          the big draw is a different
#       failure, not a slower one. Read its fence count before its timing.
#   run 2 differs from run 0               drift, not vertices -- the pair
#       that decides the question is runs 0 and 1.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b349}"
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
