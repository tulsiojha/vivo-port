#!/bin/bash
# b370: take the witness out of the experiment. Does the 65k draw still hang?
#
# WHAT THIS ANSWERS
#
# b368 saw every pipe block busy on a 65,536-point draw -- VBIF, TSE, RAS, RB,
# PC_DCALL, VFD, VPC, UCHE, SP, MARB, VSC, ARB, HLSQ, GPU_BUSY -- so the draw
# reaches the pipe and the vertex and raster paths run. But F3, the fence
# behind CP_EVENT_WRITE(CACHE_FLUSH), never landed in a 300 ms window, so the
# CP sat blocked at the barrier waiting for a drain that never came.
#
# That reading has one hole in it, and it is this project's oldest lesson: the
# instrument may be the fault. The witness read RBBM_STATUS 120,000 times in
# 300 ms -- one AHB access every 2.5 us -- while the pipe was trying to make
# progress. b366 took the same witness over 400 samples and its draw retired
# 4/4. So the two cases differ in exactly one variable: how hard the witness
# hammered the bus.
#
# This boot removes that variable. A306_RUN_WITNESS is 0: nothing reads
# RBBM_STATUS while the fence is out, and the wait loop only polls the status
# page. Same 300 ms ceiling, so the two runs are directly comparable.
#
#   F3 lands with the witness off   the hang was the instrument. b368's "never
#                                   drains" is withdrawn; the pipe runs and
#                                   drains, and the target becomes the RB's
#                                   write path.
#   F3 still missing                the deadlock is real and independent of any
#                                   instrument. The question becomes which
#                                   dependency the pipe waits on.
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

TAG="${1:-b370}"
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

echo "=== boot 1 (cap 300), live capture ${LIVE_SECS}s ==="
start_boot out/vivo-xnu-b1.img "/tmp/${TAG}-live.log" "$LIVE_SECS" || exit 2

echo "    --- witness OFF: does the 65k draw still hang? ---"
grep -a "b370 witness OFF\|step 0\|page draw into\|4/4 -- the draw" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -30

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot - recovery will handle it"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- witness OFF, from the ring ---"
grep -a "b370 witness OFF\|step 0\|page draw into\|4/4 -- the draw" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -30
echo "done"
