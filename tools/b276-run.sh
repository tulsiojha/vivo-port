#!/bin/bash
# b276: boot 1 (live-captured) then boot 2 (ring replay).
#
# The live console only exists for ~2.5 s (t=2.5..4.5) before the boot dies, so
# the reader has to be started immediately after "fastboot reboot" -- earlier
# runs slept 10-12 s first and captured nothing. The reader reopens the port in
# a loop, so starting it before the device appears is correct.
#
# The live log is NOT authoritative: the console's TX buffer loses whatever is
# queued when the device resets, so the ring in RAM is what actually pins the
# death point. Both are collected; the ring is what we reason from.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b276}"
fb() { perl -e 'alarm 90; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-200}"); do
        fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

start_boot() {
    local img="$1" out="$2" secs="$3"
    fb fastboot flash boot "$img" | tail -2
    fastboot reboot >/dev/null 2>&1
    python3 tools/m2-capture.py "$secs" "$out" >/dev/null 2>&1
    echo "    $out: $(wc -c < "$out" 2>/dev/null) bytes"
}

echo "=== boot 1 (cap 120), live capture 22 s ==="
start_boot out/vivo-xnu-b1.img "/tmp/${TAG}-live.log" 22

if wait_fastboot 220; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70
echo "done"
