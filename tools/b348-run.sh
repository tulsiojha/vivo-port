#!/bin/bash
# b348: the calibration, in bounds this time.
#
# b347 was invalid as a measurement and is recorded as such. It wrote 1,024
# CP_MEM_WRITEs at status-page dwords 1000..2023 -- but the status page is
# exactly 1024 dwords (PAGE_SIZE / 4), so 1,000 of those writes were past the
# end of the allocation. `fences 0/4 rptr 93->128` and a wedged ME there
# measure an out-of-bounds address, not the CP's appetite for consecutive
# writes. Both boots agreed, which only means the bug was deterministic.
#
# b348 keeps the question and moves the payload into the ladder buffer, which
# is 64 KiB and unused with the ladder compiled out (A306_D4_RUN_LADDER 0), so
# dwords 1000..2023 of it are ours alone. Fences stay on the status page at
# 80..83. It also counts how many of the 1,024 dwords actually hold their
# value afterwards, which separates "the stream ran" from "the stream stalled"
# without inferring either from rptr.
#
# Read it as:
#
#   wrote 1024, VBIF asserts   the bit works and the CP writes: b346's silence
#                              during a draw is evidence, and "no primitive is
#                              produced" becomes the working conclusion.
#   wrote 1024, VBIF silent    the CP wrote 4 KiB and VBIF_BUSY never moved:
#                              the four pipe bits are inert on a306, b346 is
#                              withdrawn, and the question needs another
#                              instrument (fence latency is the next one).
#   wrote 0, fences 0/4        the stream still stalls. Then the stall is real
#                              and consecutive CP_MEM_WRITEs are the cause --
#                              which would also explain the missing fences in
#                              b328 and b339.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b348}"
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
