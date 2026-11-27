#!/bin/bash
# b365: do our writes to the 3D registers stick at all?
#
# Everything in this file assumes the GRAS/RB block is taking the
# configuration. That has never been checked: this project has read back
# CP_SCRATCH_REG0, CP_RB_RPTR, CP_ME_CNTL, RBBM_STATUS, GDSCR and the VBIF
# trio -- not one GRAS or RB register. So every register comparison compares
# our *intent* with fd3's *intent*, and neither with what the silicon holds.
#
# Shape, fixed by two existing rules:
#   - a CPU write to the pipe window (dword >= 0x2000) resets the SoC, so the
#     writes are CP type-0 packets from the ring, as the stream already does;
#   - a probe controls itself, so CP_SCRATCH_REG0 (dword 0x0578, outside the
#     window) is probed first, in the same way.
#
# Only the readback is a CPU read, and that is the one part with no precedent.
# If the results are nonsense, suspect the read before the hardware.
#
#   pass 0  probe A     pass 1  probe B     pass 2  restore canonical values
#
#   control holds + a 3D register does not  -> that block is not accepting
#       writes; every register comparison in docs/08 is void and this is the
#       answer.
#   nothing holds, control included         -> the probe is wrong, not the hw.
#   everything holds                        -> the block is live; the fault is
#       that no primitive is produced, and the search moves to what feeds GRAS.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b365}"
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

echo "    --- b365 runs and target scans, live ---"
grep -a "b365\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- b365 runs and target scans, from the ring ---"
grep -a "b365\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
