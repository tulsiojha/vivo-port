#!/bin/bash
# b274: flash boot 1, let it hit its cap, then replay its ring through boot 2.
#
# Each step verifies rather than assumes, because this device has burned whole
# cycles on "fastboot reboot returned OK but nothing happened" (B49) and on
# "the flash said Finished but the write never landed".
set -uo pipefail
cd "$(dirname "$0")/.."

fb() { perl -e 'alarm 90; exec @ARGV' "$@" 2>&1; }

leave_fastboot() {
    local i j
    for i in 1 2 3; do
        fb fastboot reboot >/dev/null
        for j in $(seq 1 15); do
            fastboot devices 2>/dev/null | grep -q . || { echo "    left fastboot after ${j}s"; return 0; }
            sleep 1
        done
        echo "    reboot did not take (attempt $i), retrying"
    done
    return 1
}

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-200}"); do
        fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

echo "=== boot 1 ==="
fb fastboot flash boot out/vivo-xnu-b1.img | tail -3
leave_fastboot || { echo "!! boot 1 never started"; exit 1; }

echo "    running to the 120 s cap"
wait_fastboot 260 || { echo "!! did not return to fastboot"; exit 2; }
echo "=== back in fastboot ==="

echo "=== boot 2: replay the ring ==="
fb fastboot flash boot out/vivo-xnu-b2.img | tail -3
leave_fastboot || { echo "!! boot 2 never started"; exit 3; }

sleep 8
timeout 260 python3 tools/m2-capture.py 230 /tmp/b274-ring.log >/dev/null 2>&1
echo "captured $(wc -c < /tmp/b274-ring.log 2>/dev/null) bytes"
