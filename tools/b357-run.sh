#!/bin/bash
# b357: the same three draws as b356, with CP_WAIT_FOR_IDLE after each -- the
# packet that makes the timing mean something.
#
# b355 delivered CP_ME_INIT as the first entry of stage C3's indirect buffer
# (zero ring cost) and the pipe unblocked: 2b 8/8, 2c 4/4, canary landed, both
# draws 4/4, page draw 4/4 -- the whole ladder green in one boot. The draw still
# writes nothing (`changed 0`), but that is now a statement about the fragment
# path, not an artefact of a wedged CP.
#
# b356 asked whether the pipe executes the vertices by timing F3-F2 at 1, 1,024
# and 65,536 vertices. It got 27/30/29 ticks -- flat. That is a NULL RESULT, and
# the reason is one line of fd3: `fd3_emit_cache_flush()` (fd3_emit.h:94) begins
# with `fd_wfi(batch, ring)` and only then writes CACHE_FLUSH. The flush is the
# cache barrier; the pipe barrier is a separate packet. b349 recorded the same
# thing from the other side ("CACHE_FLUSH does not wait for the pipe") and this
# is the second timing built on it. Any measurement whose only barrier is the
# flush measures the CP.
#
# b357 inserts CP_WAIT_FOR_IDLE (0x26, one payload dword) between the draw and
# the flush. t(F3)-t(F2) now cannot land until the pipe is idle, so the vertex
# count can finally show up in this driver's numbers.
#
# Everything else is b356: three submissions, all draws, `step` 0 for all three
# (it also selects GRAS_SU_POINT_SIZE, so identical state matters), only
# NumIndices differing, ascending so a wedge at the largest cannot contaminate
# the two before it.
#
# Read it as:
#
#   f3-f2 grows with the count    the pipe executes the vertices. The vertex
#                                 path is alive, the fault is downstream in the
#                                 RB, and every `changed 0` since b319 becomes
#                                 readable again.
#   f3-f2 flat at ~30 ticks       the pipe does no work that scales with the
#                                 count. The front end never executes the
#                                 vertices; the question is PC/VFD/VSC dispatch.
#   run 0 fences 2/4 or 3/4       CP_WAIT_FOR_IDLE itself did not retire -- the
#                                 pipe never goes idle after a draw. Louder than
#                                 any tick count, and it names the pipe.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b357}"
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
grep -a "b357\|C3: IB 0x\|C3S: rewind\|C3D: 2b\|C3Y: 2c" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- me_init, 2b, drain probe from the ring ---"
grep -a "b357\|C3: IB 0x\|C3S: rewind\|C3D: 2b\|C3Y: 2c" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
