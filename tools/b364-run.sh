#!/bin/bash
# b364: is the render target reachable by the GPU at all?
#
# Every fence this project has ever used writes into the status page. Not one
# has written into the render target. So "the GPU can write memory" is proved
# for exactly one 4 KiB buffer, and `changed 0` on the target has always been
# read as "the rasteriser produced nothing" -- which assumes the target's
# physical address is reachable and that the scan reads what the GPU wrote.
# After b362 that assumption carries the whole conclusion.
#
# b363 asked this with seven consecutive CP_MEM_WRITEs and wedged the ME after
# the CP had consumed all 21 dwords (`rptr 98->119`, me=0x20000000, fences 0/4).
# That is b347/b348's mem-write burst -- the boot measured a dead CP. The tell
# is `fences 0/4` with `rptr` advanced by exactly `w`.
#
# b364 asks it with ONE CP_MEM_WRITE, emitted inside the same 144-dword mixed
# submission that b362 ran 4/4 twice:
#
#   run 0  probe dword 0 of the target      + fd3's rectlist draw
#   run 1  probe dword 16383 (last of 64 KiB) + fd3's rectlist draw
#
# So each run is a complete b362 run plus one dword, and both facts come from
# the same submission.
#
#   probe misses  THE TARGET IS NOT REACHABLE. Every changed 0 since b319 is
#                 downstream of the buffer, not the pipe; re-allocate the
#                 target rather than touch another register.
#   probe lands   the buffer and the scan are honest and the RB specifically
#                 writes nothing. Next instrument is RB_COPY (0x20ec).
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b364}"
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

echo "    --- b364 runs and target scans, live ---"
grep -a "b364\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- b364 runs and target scans, from the ring ---"
grep -a "b364\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
