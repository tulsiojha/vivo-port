#!/bin/bash
# b339: one rung, so the page draw finally runs.
#
# b337 and b338 both ended with step 2 at 2/4 (me=0, rptr == wptr: the CP
# consumed the whole stream and the fences behind it never landed), and b338
# step 2 was a DIFFERENT packet from b337 step 2:
#
#   b337 step 2   NumIndices 0
#   b338 step 2   NumIndices 1, POINT_SIZE 0x08
#
# Two different contents, the same failure, and the only thing they share is
# being the third submission in the boot. So it is a property of the ladder,
# not of the draw -- the same constraint b328 recorded ("one trustworthy rung
# per boot"), now pinned to a count.
#
# That also explains the page draw. It has never been a real measurement: it
# is always the fourth submission, and by then the CP takes nothing
# (fences 0/4, rptr unchanged). Every "the page draw changed nothing either"
# in the log since b323 was reading a submission the CP never fetched.
#
# So the ladder is one rung -- the real draw, POINT_SIZE 0x10 -- and the page
# draw becomes submission two. Both are known-good positions (step 0 and step
# 1 both reach 4/4 in b337/b338, both boots).
#
# b338 settled the point size: 0x10 (fd3's per-draw value, 1.0 px) retires
# 4/4 and still writes no pixel, so the point was not too small. 0x10 stays
# because it is the correct value, not because it is the fix.
#
# What this boot asks: does the RB write ANYWHERE? The page draw renders into
# the status page, which is the one region this driver has proved the GPU
# writes -- every fence is a write there, landing exactly where asked.
#
#   red at dw 256   BUF_BASE is raw and the RB writes; the bug is in the
#                   allocation or the scan, not the pipe
#   any other dw    the RB writes at BUF_BASE but not where the viewport says
#   nothing         no fragment reaches the RB even in memory it can reach
#
# Fence dwords: step 48..51, confirmation 52..55, canary 72, page 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b339}"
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
