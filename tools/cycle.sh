#!/bin/bash
# Two-boot test cycle for the vivo Y21L.
#
#   tools/cycle.sh [capture_seconds] [outfile]
#
# There are TWO boot images on purpose:
#
#   out/vivo-xnu-b1.img  built WITHOUT VIVO_DUMP_RAMOOPS -- the shim skips the
#                        USB settle entirely and hands off to XNU immediately.
#                        Boot 1 must be fast: the shim's watchdog bites at 35 s
#                        and every second spent enumerating USB is a second XNU
#                        does not get.
#
#   out/vivo-xnu-b2.img  built WITH VIVO_DUMP_RAMOOPS -- the shim brings up the
#                        CDC-ACM console, replays the ramoops ring from the
#                        previous boot, then continues to XNU.
#
# This bootloader refuses "fastboot boot" while locked, so images go through
# the boot partition and are triggered with "fastboot reboot".
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-80}"
# How long boot 1 runs before the op2_deadline reset fires. Must match the
# op2_deadline value baked into the cmdline by tools/mkimages.sh.
DEADLINE="${DEADLINE:-45}"
OUT="${2:-out/m2-b$(date +%H%M).log}"
B1="${B1:-out/vivo-xnu-b1.img}"
B2="${B2:-out/vivo-xnu-b2.img}"

for f in "$B1" "$B2"; do
    [[ -f "$f" ]] || { echo "no image $f" >&2; exit 1; }
done

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-90}"); do
        fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

echo "=== boot 1: $B1 ==="
fastboot flash boot "$B1" 2>&1 | grep -E "FAILED|error" && exit 1
fastboot reboot >/dev/null 2>&1
echo "    running; deadline reset at ${DEADLINE}s"
sleep "$DEADLINE"
if ! wait_fastboot 150; then
    echo "!! did not return to fastboot" >&2
    exit 2
fi
echo "=== boot 1 done, device in fastboot ==="

echo "=== boot 2: $B2, capturing ${SECS}s ==="
python3 tools/m2-capture.py "$SECS" "$OUT" >/dev/null 2>&1 &
CAP=$!
sleep 2
fastboot flash boot "$B2" 2>&1 | grep -E "FAILED|error" && { kill $CAP 2>/dev/null; exit 1; }
fastboot reboot >/dev/null 2>&1
wait $CAP 2>/dev/null

SZ=$(wc -c < "$OUT" 2>/dev/null || echo 0)
echo "=== captured $SZ bytes -> $OUT ==="
[[ "$SZ" -gt 0 ]] || { echo "!! empty capture: check that $B2 has the dump" >&2; exit 3; }
