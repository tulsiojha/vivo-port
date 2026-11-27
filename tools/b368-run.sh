#!/bin/bash
# b368: the full-width witness, taken across a draw long enough to see.
#
# b346's witness OR'd RBBM_STATUS bits 15..18 -- VBIF, TSE, RAS, RB. Those are
# the back of the pipe: a primitive that is never assembled never reaches them,
# so "pipe_busy_or == 0" cannot separate "the RB is misconfigured" from "the
# primitive died at PC or VFD", and the second is upstream of everything
# b361..b366 tested.
#
# b367 widened the mask but took the reading on a hung submission (the fence
# never landed: 120,000 samples, no early exit), so it proves nothing about a
# draw that completes. The page draw is ONE point and retires in microseconds,
# so even a healthy run has nothing for the witness to see.
#
# This boot turns the ladder on, one rung. Its step draws A306_D4_MANY_POINTS =
# 65,536 points -- b357 measured that as real work -- and op2_c3_sysmem_run
# takes the witness on exactly that fence. b367 is off, so the boot is the
# canary, the step and the page draw, with the page draw back at submission
# three where b342 put it.
#
#   VFD/VPC/PC/HLSQ/SP set, RB/TSE/RAS clear
#       the front end runs and the primitive dies between VPC and GRAS: the
#       fault is GRAS_SC / GRAS_SU setup, and the vertex path is exonerated.
#   everything set, RB included
#       the whole pipe runs, so `changed 0` is the RB's *write* path.
#   only CP bits (0,1,2,14,31)
#       the CP accepts the draw and nothing behind it starts -- the
#       CP-to-VFD handover, which no experiment has touched.
#   GPU_BUSY(31) never set
#       the instrument is blind on this part and every reading is withdrawn.
#
# The step's own scan is reported in the same boot, so "the pipe ran" and "the
# target changed" stay separable. Two boots must agree.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b368}"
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

echo "    --- witness on the 65k draw, then the page draw ---"
grep -a "b367 witness\|step 0\|page draw into\|PAGE CONFIRMED\|4/4 -- the draw" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- witness on the 65k draw, then the page draw, from the ring ---"
grep -a "b367 witness\|step 0\|page draw into\|PAGE CONFIRMED\|4/4 -- the draw" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
