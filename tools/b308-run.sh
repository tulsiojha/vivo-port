#!/bin/bash
# b308: C3 step 2b again, with the ring actually rewound.
#
# The only change from b307 is CP_RB_RPTR -> CP_RB_RPTR_WR. CP_RB_RPTR is a
# status register, so "reset both pointers" never reset the read pointer: the
# stream executed from wherever the CP already was, which is why b305/b306 lost
# exactly the first 11 dwords (C3 step 1's stream ended at WPTR=11) and why
# b306 moving the two lost fences to other STATUS words changed nothing, and
# why b307's 16-dword pad put the CP *inside* a packet and stalled it at dword
# 48. See op2_gpu_rewind() in OP2GPU8916.cpp for the full chain.
#
# Same op2_gpu=1023 = ON|TUNE|VBIF|TZ|SEC|CB|RING|IB|PIPE|STATE as b305-b307,
# on purpose: one variable, so the result is comparable to the previous three
# boots line for line.
#
# What to read, in this order:
#
#   C2: ring rewound: RPTR 0 -> 0        first boot, nothing to rewind
#   C3S: rewind: RPTR 11 -> 0            the measurement that matters
#   C3S: fences 8/8                      every group ran, head included
#   C3S: rewind 11 -> 0, fence0=landed   one-line verdict
#
# If it reads `11 -> 0` and `fence0=lost`, the rewind worked and the CP still
# drops the head -- that is the case where CP_ME_INIT becomes the suspect.
# If it reads `11 -> 11`, CP_RB_RPTR_WR is gated differently here and ME_INIT
# must not be touched yet.
#
# Flash verification matters here: b300 boot 1 failed to flash with e000404f,
# the script carried on, and boot 2 then replayed the PREVIOUS boot's ramoops
# ring -- which looked like a result but was b299's data. So a failed flash is
# retried, and a boot whose flash failed is not captured at all.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b308}"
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
        # e000404f (write) and e00002ed (read) both clear with a bootloader
        # restart; a plain retry does not.
        fb fastboot reboot-bootloader >/dev/null 2>&1
        sleep 6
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
grep -a "GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- GPU lines from the ring ---"
grep -a "GPU8916" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
