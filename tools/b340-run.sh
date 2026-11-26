#!/bin/bash
# b340: the page draw as the FIRST submission. No ladder at all.
#
# b339 made the page draw submission two and it came back 2/4 with the CP
# having consumed the whole stream (rptr 175->252). That is the same shape as
# the third-submission failures in b337/b338, so "third submission" was never
# the rule -- the failures do not line up by position:
#
#   b337  sub1 (no draw) 4/4   sub2 (draw) 4/4   sub3 (NumIndices 0)   2/4
#   b338  sub1 (no draw) 4/4   sub2 (draw) 4/4   sub3 (NumIndices 1)   2/4
#   b339  sub1 (draw)    4/4   sub2 (page draw)                        2/4
#
# So stop modelling the ordering. A306_D4_RUN_LADDER is 0: the ladder is
# compiled out entirely (kOP2D4What does not even survive into the image) and
# the page draw is the first and only submission.
#
# That is also the measurement that has never actually run. The page draw
# renders into the status page -- the one region this driver has PROVED the
# GPU writes, because every fence is a write there and lands exactly where
# asked. Since b323 the log has reported "the page draw changed nothing
# either", and every one of those was a submission the CP never fetched
# (fences 0/4, rptr unchanged).
#
#   red at dw 0 of the target   the RB writes. The 64 KiB windows were an
#                              addressing or scan problem, not a pipe problem.
#   nothing                     no fragment reaches the RB even in memory it
#                              demonstrably can reach -- so the gap is
#                              upstream: VS, FS or the PC's dispatch.
#
# b337 is the other half of this boot's evidence and it is already settled:
# with the timestamps gone, a 1-vertex draw retires 4/4 with me=0. The pipe is
# not stuck. This boot asks whether it renders.
#
# Fence dwords: step 48..51 (unused now), confirmation 52..55, canary 72,
# page 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b340}"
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
