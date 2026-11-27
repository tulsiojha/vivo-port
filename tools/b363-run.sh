#!/bin/bash
# b363: is the render target reachable by the GPU at all?
#
# Every fence this project has ever used writes into the status page. Not one
# has written into the render target. So "the GPU can write memory" is proved
# for exactly one 4 KiB buffer, and `changed 0` on the target has always been
# read as "the rasteriser produced nothing" -- which assumes the target's
# physical address is reachable and that the scan reads what the GPU wrote.
# After b362 that assumption carries the entire conclusion.
#
#   run 0  three CP_MEM_WRITEs INSIDE the target -- dwords 0, 64 and 4095,
#          values 0xdeadbe01/02/03 -- then four fences on the status page as
#          the completion signal. CP_MEM_WRITE is the one mechanism already
#          proved on every boot. Distinct values at three offsets, so a write
#          that lands in the wrong place shows as a value in the wrong place.
#   run 1  fd3's rectlist into the same target, same boot, to confirm this
#          boot reproduces b362.
#
#   run 0 misses  THE TARGET IS NOT REACHABLE. Every changed 0 since b319 is
#                 downstream of the buffer, not the pipe, and the next move is
#                 to re-allocate the target rather than touch a register.
#   run 0 hits    the buffer and the scan are honest and the RB specifically
#                 writes nothing. Next instrument is RB_COPY (0x20ec).
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b363}"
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

echo "    --- b363 runs and target scans, live ---"
grep -a "b363\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- b363 runs and target scans, from the ring ---"
grep -a "b363\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
