#!/bin/bash
# b369: the same witness, sparse enough that it cannot starve the pipe.
#
# b368 answered the question it was built for: on a 65,536-point draw EVERY
# block asserted -- VBIF, TSE, RAS, RB, PC_DCALL, VFD, VPC, UCHE, SP, MARB,
# VSC, ARB, HLSQ, GPU_BUSY -- so the draw reaches the pipe and the vertex and
# raster paths run. `changed 0` is the RB's write path, not a missing
# primitive. Only PC_VSD and TPL1 stayed clear, and neither is surprising.
#
# But b368 also produced a hang, and its own instrument is a suspect:
#
#   b366  witness over   400 samples -> the page draw retired 4/4
#   b367  witness over 120,000       -> the submission hung
#   b368  witness over 120,000       -> the submission hung
#
# The loop runs long BECAUSE the fence did not land, so that is correlation
# and not proof. But 120,000 AHB reads in 300 ms is one every 2.5 us, and this
# file already carries the lesson from CACHE_FLUSH_TS -- an instrument that
# stands in the pipe's way creates the stall it measures.
#
# So: ONE read per millisecond for 300 ms. Coverage goes up (the whole window
# instead of the first 400 us) and traffic goes down 400x. Two extra numbers
# come back with it:
#
#   firstPipe   the iteration at which any pipe bit first asserted
#   lastChange  the iteration at which RBBM_STATUS last changed at all
#
#   F3 lands, blocks all set     the pipe runs AND drains; b368's hang was the
#                                instrument, and "never drains" is withdrawn.
#   F3 missing, lastChange early the pipe genuinely deadlocks with every block
#                                engaged -- confirmed by a witness that cannot
#                                starve it. The fault is a dependency the pipe
#                                waits on and never gets.
#   F3 missing, lastChange late  the pipe is crawling, not stuck. b357 measured
#                                65,536 vertices at 131,229 ticks, so then the
#                                question is throughput, not deadlock.
#   F3 missing, blocks clear     contradicts b368; suspect the sampling.
#
# Two boots must agree.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b369}"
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

echo "    --- sparse witness on the 65k draw, then the page draw ---"
grep -a "b367 witness\|step 0\|page draw into\|PAGE CONFIRMED\|4/4 -- the draw" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- sparse witness, from the ring ---"
grep -a "b367 witness\|step 0\|page draw into\|PAGE CONFIRMED\|4/4 -- the draw" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
