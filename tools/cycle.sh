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
# How long boot 1 runs before the op2_maxboot cap fires. Must match the
# op2_maxboot value baked into the cmdline by tools/mkimages.sh.
DEADLINE="${DEADLINE:-305}"
# How long to wait for the device to come back to fastboot after boot 1. The
# reset is triggered by the op2_maxboot cap, so this only has to cover the
# reset + LK enumeration.
FBWAIT="${FBWAIT:-180}"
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

# Flash the boot partition and verify the transfer really completed.
#
# The old form was `fastboot flash ... | grep FAILED && exit 1`, which is
# inverted under `set -o pipefail`: the pipeline reports fastboot's non-zero
# status even when grep matched, so the guard never fired and the script
# happily continued after a failed write (B41).
flash_boot() {
    local img="$1" out
    out=$(fastboot flash boot "$img" 2>&1)
    printf '%s\n' "$out" | sed 's/^/    /'
    if printf '%s\n' "$out" | grep -q "FAILED"; then
        return 1
    fi
    printf '%s\n' "$out" | grep -q "Finished" || return 1
    return 0
}

if ! wait_fastboot 60; then
    echo "!! device not in fastboot" >&2
    exit 4
fi

echo "=== boot 1: $B1 ==="
flash_boot "$B1" || { echo "!! flash failed" >&2; exit 1; }
fastboot reboot >/dev/null 2>&1
echo "    running; hard cap at ${DEADLINE}s"
sleep "$DEADLINE"
if ! wait_fastboot "$FBWAIT"; then
    echo "!! did not return to fastboot" >&2
    exit 2
fi
echo "=== boot 1 done, device in fastboot ==="

echo "=== boot 2: $B2, capturing ${SECS}s ==="
python3 tools/m2-capture.py "$SECS" "$OUT" >/dev/null 2>&1 &
CAP=$!
sleep 2
if ! flash_boot "$B2"; then
    kill "$CAP" 2>/dev/null
    echo "!! flash failed" >&2
    exit 1
fi
fastboot reboot >/dev/null 2>&1
wait "$CAP" 2>/dev/null

SZ=$(wc -c < "$OUT" 2>/dev/null || echo 0)
echo "=== captured $SZ bytes -> $OUT ==="
[[ "$SZ" -gt 0 ]] || { echo "!! empty capture: check that $B2 has the dump" >&2; exit 3; }
