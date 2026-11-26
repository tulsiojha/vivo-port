#!/bin/bash
# b328: b327's probe with the control fixed. addr_hi is the third dword.
#
# b327 asked the pipe to report its own stages and failed its own control:
#
#   step 0 ts ctrl=0xdeadbeef vs=0xdeadbeef ps=0xdeadbeef   (fences 3/3)
#
# 0xdeadbeef is A306_FILL -- nothing was written, while the barrier fence after
# it landed. So `CP_EVENT_WRITE, 3` is event / addr_lo / **addr_hi**, not
# event / addr / value: the third dword I sent was a sentinel like 0xc3d5b001,
# which makes a 64-bit address of 0xc3d5b001_91b25000 -- far outside RAM, and a
# write there simply does not happen.
#
# That retracts an assumption the docs have been carrying since C3. C3 logged
# "CACHE_FLUSH_TS retired - the CP completed a flush handshake with UCHE" and
# emitted the same 3-dword packet with a sentinel in the third slot. The CP
# continuing past the flush is what that line proves; it never proved a
# timestamp was written anywhere. The packet was malformed then too, and the
# only reason it looked healthy is that nothing read the target dword.
#
# b328 is the same probe with addr_hi = 0 and the sentinel left in the page:
#
#   dw 80  CACHE_FLUSH_TS (4)   control, proven shape, now with a real address
#   dw 82  VS_DONE_TS      (2)  the vertex stage drained
#   dw 84  PS_DONE_TS      (3)  the fragment stage drained
#
# All three rungs are now the identical control draw, because b326 falsified the
# two variables they used to differ in (PRIM_TYPE 1 and PC_PRIM_VTX_CNTL). Three
# samples of one measurement per boot, six across the two boots: if they
# disagree, that is a fact about the probe, not about the pipe.
#
# Read it as:
#
#   ctrl fires, vs fires       the draw reaches the SP. The gap is downstream:
#                              rasterisation, VPC, or the RB's write path.
#   ctrl fires, vs silent      the draw does not reach the SP. The question is
#                              then what the PC accepts as a draw at all, not
#                              what the SP is missing.
#   ctrl still silent          the 3-dword form does not write on this part in
#                              any reading. Then the pipe cannot be interrogated
#                              this way, and the next probe is behavioural: a
#                              degenerate primitive is the remaining suspect, so
#                              draw something that is not a single point.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b328}"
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
