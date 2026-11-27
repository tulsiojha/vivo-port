#!/bin/bash
# b355: CP_ME_INIT as the first packet of stage C3's indirect buffer, so it costs
# the ring zero dwords -- and the ladder finally runs with the ME initialised.
#
# b349 established the shape of the failure with a pipe-drain probe: the first
# draw is accepted (F2 lands, fences 4/4) and never leaves the pipe, and a second
# draw blocks at CP_DRAW_INDX (fences 2/4) -- on both boots, with the vertex
# counts swapped. Accepted-and-never-dispatched, followed by cannot-be-accepted,
# is what a ring-out queue that never drains looks like from the ring.
#
# b352 sent the packet mainline sends and this port never did -- CP_ME_INIT,
# opcode 0x48, 17 payload dwords, the last statement of a3xx_hw_init(). It
# retired. b353 delivered it through a three-dword indirect buffer at ring[0..2];
# it executed. Both boots then lost the 2b state stage (0/8 fences, ME_BUSY,
# AHB_ERR 0x10100084 where b350 has 0x0000009c). b354 removed the packet and kept
# the three-dword buffer: 2b still landed 0/8. So the packet was never the
# cause -- any change to the ring's end pointer before 2b is, because 2b's fixed
# 16-dword sacrificial head is only correct when the ring ends at 11:
#
#   b350  C2 ring[0..4] WPTR 5,  C3 IB ring[5..7]  WPTR 11  -> 2b rewind 11->16  8/8
#   b353  C2 ring[3..7] WPTR 8,  C3 IB ring[8..10] WPTR 14  -> 2b rewind 14->16  0/8
#   b354  same as b353, no packet in the IB                  -> 2b rewind 14->16  0/8
#
# b355 therefore restores the ring to b350's geometry exactly and moves the
# packet into the buffer that is already being submitted:
#
#   b350  C2 ring[0..4] WPTR 5,  C3 IB ring[5..7] -> 15 dw, WPTR 11
#   b355  C2 ring[0..4] WPTR 5,  C3 IB ring[5..7] -> 36 dw, WPTR 11
#
# The buffer's dword count is a field in that three-dword ring packet, so growing
# it costs the ring nothing. CP_ME_INIT runs before the 3D reachability sweep and
# before 2b uploads any state, so every draw in this boot happens with the ME
# initialised -- and 2b's rewind still sees 11, which is the only configuration
# known to reach the ladder.
#
# The buffer gains a witness between the packet and C3's own words: a
# CP_MEM_WRITE of 0x1e17c0de to status dword 120. C3's own scratch write ("pre")
# follows it, so:
#
#   witness lands, pre lands     CP_ME_INIT executed and the ME continued.
#   witness missing, pre lands   impossible -- pre comes after.
#   both missing                 CP_ME_INIT stopped the ME.
#
# Read it as:
#
#   C3: b355 me_init witness ... EXECUTED, 2b 8/8, ladder runs
#       the question b349 posed is finally asked with the ME initialised.
#       b350 run 1 lands 4/4 (the pipe drained) or stops at F2 as before
#       (the init was not it) -- and the target scan says whether a fragment
#       reached the RB for the first time.
#   C3: b355 me_init witness ... EXECUTED, 2b 0/8
#       the packet is not the last variable: 2b's head is being rebuilt next,
#       against the real resume point rather than the rewind's read-back.
#   witness DID NOT EXECUTE
#       CP_ME_INIT wedges the ME inside an IB where the same packet in the
#       ring did not. That is a fact about the IB, not the packet.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b355}"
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

echo "    --- me_init, 2b, drain probe seen live ---"
grep -a "b355\|b350 run\|C3: IB 0x\|C3S: rewind\|C3D: 2b\|C3Y: 2c\|C3Y: b350 target" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- me_init, 2b, drain probe from the ring ---"
grep -a "b355\|b350 run\|C3: IB 0x\|C3S: rewind\|C3D: 2b\|C3Y: 2c\|C3Y: b350 target" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
