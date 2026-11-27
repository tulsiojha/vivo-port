#!/bin/bash
# b347: calibrate the instrument. CP-only bus traffic, no draw.
#
# b346 measured `pipe_busy_or == 0` across 120,000 CPU samples while the CP's
# own busy bits asserted. That is consistent with "the pipe never executes"
# and equally consistent with "VBIF_BUSY / TSE_BUSY / RAS_BUSY / RB_BUSY are
# inert on a306". Different conclusions, different next steps, and b346 cannot
# separate them.
#
# b347 is a calibration, not a draw. The stream is 1,024 back-to-back
# CP_MEM_WRITE packets -- 4 KiB of bus traffic with no front end, no shader,
# no state -- with the same sampler attached and four fences at the end.
#
# One dword per packet on purpose. adreno_pm4.xml declares CP_MEM_WRITE as
# ADDR_LO, ADDR_HI, then data, but this board only ever wrote the 32-bit form
# ([addr][value], count 2); the 64-bit form wrote 0 in stage C2. A long packet
# would have to pick one layout and could desynchronise the stream, which
# would make fences 0/4 mean "bad packet" rather than "the bit is inert" --
# the exact ambiguity this boot exists to remove.
#
# The ladder is compiled out (A306_D4_RUN_LADDER 0) because a draw cannot
# answer this question and would only add a hang risk.
#
# Read it as:
#
#   VBIF_BUSY asserts   the bit works. Its silence during a draw then means
#                       the 3D path never touched memory, "no primitive is
#                       produced" becomes the working conclusion, and b346's
#                       result stands with a control behind it.
#   VBIF_BUSY stays 0   the four pipe bits are inert here. b346's result is
#                       withdrawn, not confirmed, and the question has to be
#                       asked another way.
#   fences 0/4          the packet shape is wrong, not the bit. Nothing about
#                       the pipe can be concluded.
#
# Fence dwords 80..83.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b347}"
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
