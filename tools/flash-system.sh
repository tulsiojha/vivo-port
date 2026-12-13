#!/bin/bash
#
# Flash the 3.0 GB system partition (out/ios12-root.hfs), with the retry
# behaviour this device actually needs.
#
# What the failures looked like on 2026-11-28, all on the same image:
#
#   attempt 1  e00002c0   finished in 0.001s   <- stale handle, device not ready
#   attempt 2  e00002ed   finished in 9.011s   <- transient, needs ~8 s
#   attempt 3  e000404f   finished in 0.002s   <- bootloader wedged, reboot it
#
# The tell is the total time: a failure in milliseconds never touched the
# device, so retrying the write without re-establishing it just fails again.
# A failure after a few seconds got partway and hit a USB stall.
#
# So every attempt here re-establishes the device first (reboot-bootloader
# when it is wedged, otherwise a settle delay), and only then writes.
#
# Usage: tools/flash-system.sh [IMAGE] [ATTEMPTS]
#
set -uo pipefail
cd "$(dirname "$0")/.."

IMG="${1:-out/ios12-root.hfs}"
ATTEMPTS="${2:-6}"
LOG=/tmp/flash-system.log
FB=~/Downloads/vivo_fastboot/fastboot
fb() { perl -e 'alarm 900; exec @ARGV' "$@" 2>&1; }

if [[ ! -f "$IMG" ]]; then
    echo "!! $IMG missing"; exit 2
fi
echo "=== system flash: $IMG ($(du -h "$IMG" | cut -f1)) ==="

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-60}"); do
        fb "$FB" devices 2>/dev/null | grep -q . && return 0
        sleep 2
    done
    return 1
}

for attempt in $(seq 1 "$ATTEMPTS"); do
    echo "--- attempt $attempt/$ATTEMPTS"

    if ! wait_fastboot 30; then
        echo "    no fastboot; trying reboot-bootloader blind"
        fb "$FB" reboot-bootloader >/dev/null 2>&1
        sleep 10
        wait_fastboot 60 || { echo "    still no device"; continue; }
    fi

    # Let the handle settle before writing. This is the step whose absence
    # produced the 0.001 s failures.
    sleep 8

    rm -f "$LOG"
    # b654 -- -S64M, not -S150M. 150 MB chunks die at `e00002ed` after 2 of 21
    # chunks on this bootloader; 64 MB is the measured-good size and completes
    # the 3.0 GB image in ~185 s. The value was 150M here while the notes said
    # 64M, which is how a "known-good" script keeps failing.
    if fb "$FB" flash system "$IMG" -S64M > "$LOG" 2>&1; then
        echo "    OK -- $(tr '\r' '\n' < "$LOG" | grep -ac OKAY) chunks OKAY"
        tr '\r' '\n' < "$LOG" | tail -2 | sed 's/^/    /'
        exit 0
    fi

    echo "    FAILED:"
    tr '\r' '\n' < "$LOG" | grep -a "ERROR\|FAILED\|finished" | tail -3 | sed 's/^/      /'

    if grep -qa "e000404f" "$LOG"; then
        echo "    e000404f -> bootloader wedged; rebooting it"
        fb "$FB" reboot-bootloader >/dev/null 2>&1
        sleep 12
    elif grep -qa "e00002ed\|e00002c0" "$LOG"; then
        echo "    transient USB status; settling"
        sleep 10
    fi
done

echo "!! system flash failed after $ATTEMPTS attempts"
exit 2
