#!/bin/bash
# b327: stop asking registers, ask the pipe. Timestamps with a control.
#
# b326 closed the draw packet: the initiator's PRIM_TYPE 9 and PC_PRIM_VTX_CNTL 9
# both retire 3/3 with changed 0, and 0x21ec turns out to have no primtype field
# at all. b325 closed the vertex-fetch block the same way. Every state group and
# every packet variant this project can source from fd3 now retires with
# `fences 3/3 changed 0`.
#
# A fence cannot answer the next question (CP_MEM_WRITE is CP-side, and the
# CACHE_FLUSH barrier only says the pipe drained). The draw's effect cannot
# answer it either, because there is no effect. So this boot asks the pipe to
# report its own stages, and it does it with the one packet shape this part has
# already retired:
#
#   C3 logs "CACHE_FLUSH_TS retired - the CP completed a flush handshake with
#   UCHE", from `CP_EVENT_WRITE, 3` = event / 32-bit address / value.
#
# The same shape, three times, after the draw and before the CACHE_FLUSH barrier:
#
#   dw 80  CACHE_FLUSH_TS (4)   control -- proven on this silicon
#   dw 82  VS_DONE_TS      (2)  the vertex stage drained
#   dw 84  PS_DONE_TS      (3)  the fragment stage drained
#
# The control is the whole point. Without it, "VS_DONE_TS did not write" has two
# readings -- the pipe never dispatched the VS, or the hardware ignored the
# packet -- and those are opposite conclusions from the same blank dword. With
# it, one boot splits the remaining space:
#
#   ctrl fires, vs fires       the draw reaches the SP. The gap is downstream:
#                              rasterisation, VPC, or the RB's write path.
#   ctrl fires, vs does not    the draw does not reach the SP at all. Then the
#                              question is what the PC/VSC accepts as a draw,
#                              not what the SP is missing.
#   ctrl does not fire         the three-event shape is wrong on this part and
#                              nothing in the line means anything. The next
#                              boot is then a packet-format experiment, and the
#                              ladder's other lines stay unread.
#
# The three rungs are b326's, unchanged, so the probe runs three times per boot
# and twice across boots -- six samples of one measurement, and a repeatability
# check for free. Their two variables are already falsified, so a rung that
# disagrees with its neighbours is a signal about the probe, not about them.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b327}"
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
