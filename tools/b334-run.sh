#!/bin/bash
# b334: a drain point before the draw -- CP_WAIT_FOR_IDLE, never emitted before.
#
# b333 left the state field-for-field identical to fd3 and the draw still hangs:
# fences 2/3, me=0x20000000, both boots. Draw packet, PC_PRIM_VTX_CNTL 0x240,
# the VFD group, the RB group, the SP group and the shader have all been checked
# against the reference and match. So the difference is sequencing, not a value.
#
# The driver has never emitted CP_WAIT_FOR_IDLE (0x26). The comment that explains
# why was written for the C3 probe: "it retires only when the engine reports
# idle, and we do not yet know that it ever will; a wait packet that never
# retires would block the ring". That reason expired at b329 -- me=0 with the
# barrier completing proves the engine does report idle.
#
# freedreno brackets its state with it:
#
#   fr_rb.h:392     OUT_WFI()  = CP_WAIT_FOR_IDLE, 1 dword, 0
#   a3xx_gpu.c:64   HLSQ_FLUSH -> CP_WAIT_FOR_IDLE -> CACHE_FLUSH_TS
#
# We have the flush and the timestamp and no wait between them.
#
# b334 emits it once, after every state group and after F1 has already proved
# the state retired -- so the pipe is known idle there and the wait cannot be
# the thing that hangs. One variable, nothing else changed.
#
# Read it as:
#
#   pipe finishes, VS fires, pixel appears   the missing drain point was it.
#   pipe finishes, VS silent                the pipe is no longer wedged: the
#                                           draw now retires and does nothing,
#                                           which is the pre-b331 regime and
#                                           means the wait changed the timing
#                                           but not the dispatch.
#   pipe still wedged (2/3, me=BUSY)        the drain point was not it. Then the
#                                           draw hangs with the pipe already
#                                           idle and every value matching, which
#                                           points at the fetch itself: the
#                                           VFD is asked for a vertex it cannot
#                                           produce.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b334}"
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
