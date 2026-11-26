#!/bin/bash
# b329: the event packet, finally matching the only description of it we have.
#
# b328 set addr_hi to 0 and the control was still silent:
#
#   step 0 ts ctrl=0xdeadbeef vs=0xdeadbeef ps=0xdeadbeef   fences 3/3
#   step 1 ts ctrl=0xdeadbeef vs=0xdeadbeef ps=0xdeadbeef   fences 2/3
#
# So the address was never the fault. Two things came out of that boot:
#
# 1. b327's explanation of step 1 is dead. b328's three rungs are the identical
#    control draw -- `(void)step` is in the source -- and step 1 still went 2/3
#    while step 0 went 3/3. Identical streams cannot differ, so the stall is not
#    the packet contents; it is the second submission in a boot. b327's "the
#    malformed event packet wedged the pipe" was a story told about a coincidence.
#
# 2. The packet has never matched its own specification. adreno_pm4.xml declares
#    the CP_EVENT_WRITE domain as FOUR dwords:
#
#      0  EVENT 0:7 | TIMESTAMP bit 30 | IRQ bit 31
#      1  ADDR_0_LO
#      2  ADDR_0_HI
#      3  undocumented
#
#    annotated "when set, write back timestamp instead of value from packet".
#    b327 and b328 both sent three dwords with bit 30 clear. freedreno offers no
#    counter-example to check against: fd_event_write() (freedreno_batch.h) is
#    always ONE dword with no address, and fd3 uses it that way for CACHE_FLUSH,
#    HLSQ_FLUSH and ZPASS_DONE. The address-carrying form has no reference
#    implementation on a3xx at all, so the XML is the only authority -- and we
#    were not following it.
#
# b329 follows it: four dwords, TIMESTAMP set, and the control emitted on BOTH
# sides of the draw.
#
#   dw 80  CACHE_FLUSH_TS (4)  control, BEFORE the draw
#   dw 82  VS_DONE_TS      (2)  the vertex stage drained
#   dw 84  PS_DONE_TS      (3)  the fragment stage drained
#   dw 86  CACHE_FLUSH_TS (4)  control, AFTER the draw
#
# The pre-draw control is the important change. b327/b328 put the control after
# the draw, so a silent control could not be distinguished from a draw that
# wedged the CP before the events were reached. Now the form is tested with
# nothing else in flight.
#
# Read it as:
#
#   dw80 or dw86 fires, vs fires   the draw reaches the SP. The gap is
#                                  downstream: rasterisation, VPC, or the RB.
#   dw80 or dw86 fires, vs silent  the draw does not reach the SP. The question
#                                  is what the PC accepts as a draw, not what
#                                  the SP is missing.
#   neither control fires          the address-carrying event does not write on
#                                  this part under any reading we can source.
#                                  The pipe cannot be interrogated this way;
#                                  2e is then closed on a fact, not a guess,
#                                  and the next probe is behavioural.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b329}"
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
