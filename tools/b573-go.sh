#!/bin/bash
#
# b573-go.sh -- flash and capture b573 without the runner's fastboot wait.
#
# The runner's wait_fastboot() loops on `fb devices` inside a background task
# and has twice taken minutes to notice a device that `fastboot devices` reports
# instantly from a foreground shell. This script does the same job with a plain
# call: wait for the mode word, flash, reboot, capture, then run the verdict
# that lives in tools/b573-run.sh (extracted, not copied, so the two cannot
# drift).
#
set -u
cd "$(dirname "$0")/.." || exit 1

FB=~/Downloads/vivo_fastboot/fastboot
IMG=out/b573-b1.img
LOG=/tmp/b573-live.log
SECS="${1:-480}"
WAIT="${2:-1800}"

[ -s "$IMG" ] || { echo "!! no $IMG"; exit 2; }

echo "=== waiting for fastboot (plain poll, up to ${WAIT}s) ==="
i=0
while [ "$i" -lt "$WAIT" ]; do
    out=$("$FB" devices 2>/dev/null)
    case "$out" in
    *fastboot*) echo "    device: $out"; break ;;
    esac
    i=$((i + 5))
    sleep 5
done
[ "$i" -lt "$WAIT" ] || { echo "!! no fastboot after ${WAIT}s"; exit 2; }

echo "=== flash $IMG ==="
if ! "$FB" flash boot "$IMG" 2>&1 | tail -3; then
    echo "!! flash failed"; exit 2
fi
"$FB" reboot >/dev/null 2>&1
rm -f "$LOG"

echo "=== capture ${SECS}s ==="
python3 tools/m2-capture.py "$SECS" "$LOG" >/dev/null 2>&1
echo "    $LOG: $(wc -c < "$LOG") bytes"

echo "=== verdict ==="
awk '/^python3 - "\$L" <<.PY.$/{f=1;next} /^PY$/{f=0} f' tools/b573-run.sh > /tmp/v573-run.py
python3 /tmp/v573-run.py "$LOG"
