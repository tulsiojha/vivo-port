#!/bin/bash
# b353: CP_ME_INIT, sent through an indirect buffer so the ring layout does not
# move -- the confound that made b352 unreadable.
#
# b349 established the shape of the failure with a pipe-drain probe: the first
# draw is accepted (F2 lands, fences 4/4) and never leaves the pipe, and a
# second draw blocks at CP_DRAW_INDX (fences 2/4) -- on both boots, with the
# vertex counts swapped. Accepted-and-never-dispatched, followed by
# cannot-be-accepted, is what a ring-out queue that never drains looks like from
# the ring.
#
# b352 therefore sent the one packet mainline sends and this port never did:
# CP_ME_INIT (0x48, 17 payload dwords), the last statement of a3xx_hw_init().
# It RETIRED on both boots:
#
#   C2: b352 me_init: 18 dwords at ring[0], rptr=18 (want 18) after 0 ms,
#       wptr=18 me=0x00000001 me_status=0x84aeb4b0 -> RETIRED
#
# and it answered nothing about the draw, because it was confounded: 18 dwords
# at ring[0] pushed C2's tail 5 -> 23 and the C3 indirect buffer's end 11 -> 29.
# The 2b stage rewinds, and the rewind rounds RPTR UP to the next 16-dword
# boundary (b350: 11 -> 16, b352: 29 -> 32). 2b's stream carries a fixed 16-dword
# sacrificial head sized for that 16, so with the CP resuming at 32 it started
# mid-packet:
#
#   C3S: rewind: RPTR 29 -> 32, primer at 19
#   C3S: fences 0/8 ... RPTR=136 WPTR=136
#   C3D: 2b landed 0/8 fences - not programming draw state
#   C3Y: 2c landed 0/4 groups - not drawing
#
# The ladder never ran. b353 keeps CP_ME_INIT and removes the confound: the
# packet moves into its own indirect buffer and the ring gets a three-dword
# CP_INDIRECT_BUFFER. Three dwords instead of eighteen puts the ring's end
# pointer back on b350's numbers exactly:
#
#   b350   C2 at ring[0..4], WPTR 5, C3 IB at ring[5..7],  WPTR 11
#   b353   C2 at ring[3..7], WPTR 8, C3 IB at ring[8..10], WPTR 11
#
# so 2b's rewind still rounds 11 -> 16 and its 16-dword head is still right.
# Every stage downstream of C2 is the b350 configuration.
#
# The buffer ends with a CP_MEM_WRITE of its own magic, after CP_ME_INIT, so the
# witness is a fact about the packet and not about the ring pointer.
#
# Read it as:
#
#   b353 me_init ... EXECUTED      CP_ME_INIT ran. The rest of the boot then
#                                  answers the real question: b350 run 1 lands
#                                  4/4 (the pipe drained) or stops at F2 as
#                                  before (the init was not it).
#   ... DID NOT EXECUTE,
#   C2 magic lands                 the ring ran, the buffer was skipped -- an
#                                  IB-at-arm problem. Next experiment is where
#                                  the IB sits, not the ME.
#   ... DID NOT EXECUTE,
#   C2 magic missing               the ring did not run at all.
#   line absent                    hwInit/ringStart never reached it.
#
# The b350 drain probe is unchanged and still runs after, so a change in the
# draw is attributable to CP_ME_INIT and nothing else.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b353}"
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

echo "    --- me_init + drain probe seen live ---"
grep -a "b353\|b350 run\|C3S: rewind\|C3D: 2b\|C3Y: 2c\|C2: ME unhalt" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- me_init + drain probe from the ring ---"
grep -a "b353\|b350 run\|C3S: rewind\|C3D: 2b\|C3Y: 2c\|C2: ME unhalt" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
