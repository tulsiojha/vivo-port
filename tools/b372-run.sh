#!/bin/bash
# b372: the threshold, plus the guard that stops a wedge taking the boot.
#
# WHAT THIS FIXES
#
# The image that looped was b368/b369: the ladder was switched ON and the one
# rung drew 65,536 points. b368 established, on four identical boots, that the
# pipe runs -- every block in RBBM_STATUS asserts -- and that it never drains:
# F2 lands, so the CP accepted CP_DRAW_INDX, and F3 behind
# CP_EVENT_WRITE(CACHE_FLUSH) never does, so the CP parks at the barrier. The
# page draw was then submitted anyway, onto a CP that will never fetch it.
#
# The diff b366 -> b368 says the same thing structurally: five functional
# changes, and only ONE of them adds packets to the ring -- A306_D4_RUN_LADDER
# 0 -> 1. That is the boot-loop cause. (b367 looped for a different reason,
# two extra submissions in front of the draw, and is switched off.)
#
# So this build does two things:
#
#   1. THE GUARD. drawSysmem() sets `wedged` when a ladder step fails to reach
#      4/4 and returns before the page draw and the confirmation. A parked CP
#      gets no second submission. This is the fix -- it is what makes the image
#      bootable regardless of what the pipe does.
#
#   2. THE COUNT. A306_D4_MANY_POINTS 65,536 -> 1,024. One point retires 4/4;
#      65,536 never drains. The count is the only variable between them, so it
#      is the cheapest measurement left.
#
# WHAT EACH OUTCOME MEANS
#
#   step 0: fences 4/4, changed 0    the pipe drains small batches and not
#                                    large ones. The fault is a LIMIT (depth,
#                                    a counter, point-size expansion), not an
#                                    ordering deadlock. Next: bisect the count
#                                    that first fails.
#   step 0: fences 3/4, then WEDGED  the pipe cannot complete ANY multi-
#                                    primitive batch. The count is irrelevant;
#                                    the next experiment is the barrier.
#   step 0: fences 2/4               the CP stops AT the draw, contradicting
#                                    b368 -- the count is a red herring.
#   changed != 0                     first pixel. Nothing else matters.
#
# Either way the guard fires before the page draw, so the worst case is an
# experiment that reports its own failure and returns -- not a loop.
#
# WHY THE DEVICE CANNOT BE LEFT LOOPING
#
# A boot whose pipe wedges dies in vfsinit (the wedged pipe holds the memory
# system), panics, resets into the same image and does it again -- b367 and
# b368 both left the phone in that loop, four boots in 30 s. So this script
# traps EXIT and, on every path including failure, flashes out/recovery-b1.img
# (built with op2_gpu=0, no GPU stage at all) and boots it. The device always
# ends on a bootable image.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b372}"
LIVE_SECS="${2:-30}"
RECOVERY="out/recovery-b1.img"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

recover() {
    local attempt
    echo "=== recovery: flashing the safe image so the device is not left looping ==="
    for attempt in 1 2 3 4 5 6 7 8; do
        if wait_fastboot 150; then
            if fb fastboot flash boot "$RECOVERY" >/tmp/flash-rec.log 2>&1; then
                tail -2 /tmp/flash-rec.log | sed 's/^/    /'
                fb fastboot reboot >/dev/null 2>&1
                echo "    RECOVERED - safe image (op2_gpu=0) flashed and booted"
                return 0
            fi
            echo "    recovery flash attempt ${attempt} failed"
        else
            echo "    recovery attempt ${attempt}: no fastboot yet"
        fi
        sleep 4
    done
    echo "!! RECOVERY FAILED - the device may need a manual power cycle"
    return 1
}
trap recover EXIT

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

SHOW='step 0\|WEDGED at step\|threshold question\|page draw into\|4/4 -- the draw\|nothing after step'

echo "=== boot 1 (cap 300), live capture ${LIVE_SECS}s ==="
start_boot out/vivo-xnu-b1.img "/tmp/${TAG}-live.log" "$LIVE_SECS" || exit 2

echo "    --- 1,024 points: does the pipe drain, and did the guard fire? ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -30

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot - recovery will handle it"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- same lines, from the ring ---"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -30
echo "done"
