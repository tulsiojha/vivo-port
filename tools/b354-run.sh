#!/bin/bash
# b354: the control for b353 -- same ring layout, same indirect buffer, same
# witness, and the 18-dword CP_ME_INIT packet removed.
#
# b353 put CP_ME_INIT in an indirect buffer so the packet cost the ring three
# dwords instead of eighteen, keeping the ring's end pointer where b350 left it.
# It EXECUTED on both boots -- the witness word the buffer writes after the
# packet landed -- and the 2b state stage still failed:
#
#   C2: b353 me_init: 21 dwords in IB 0x91b26000, ring[0..2] = IB,
#       witness 120 (want 0x1e17c0de got 0x1e17c0de) after 0 ms,
#       rptr=3 wptr=3 me=0x00000001 me_status=0x86a634a9 -> EXECUTED
#   C3S: rewind: RPTR 14 -> 16 (RB_CNTL=0x0800000c), primer at 19
#   C3S: ME_CNTL 0x18000000 -> 0x20000000 ME_STATUS 0x86a634a9
#        RPTR=136 WPTR=136 RBBM=0x80004001 AHB_ERR=0x10100084
#   C3S: rewind 14 -> 16, fence0=lost
#   C3D: 2b landed 0/8 fences - not programming draw state
#   C3Y: 2c landed 0/4 groups - not drawing
#
# Compare b350's same stage, which is the same code and the same stream:
#
#   C3S: rewind: RPTR 11 -> 16 ... fences 8/8
#   C3S: ME_CNTL 0x18000000 -> 0x00000000 ... AHB_ERR=0x0000009c
#
# Two differences are candidates and b354 has to separate them:
#
#   (a) CP_ME_INIT ran, so the ME's own state is different. The witness says
#       the packet executed; the AHB error and ME_BUSY say something then went
#       wrong inside 2b that never goes wrong without it.
#   (b) the ring's end pointer before the 2b rewind is 14 instead of 11 (the
#       indirect buffer costs three dwords). Both round up to 16, which is what
#       the rewind reports and what 2b's 16-dword head is sized for -- but 14
#       is not 11 and b350 is the only configuration known to work.
#
# b354 removes (a) and keeps (b) exactly: A306_ME_INIT_PACKET = 0, so the
# indirect buffer holds only its witness write, the ring still starts with the
# three-dword CP_INDIRECT_BUFFER, C2 still ends at WPTR 8, the C3 indirect
# buffer still ends at WPTR 14, and the 2b rewind still reports 14 -> 16.
#
# Read it as:
#
#   witness lands, 2b 8/8     CP_ME_INIT is what breaks the 2b stage. That is
#                             a finding in its own right: the packet mainline
#                             sends on every init wedges this port's state
#                             upload, and the next question is which of its 17
#                             dwords does it.
#   witness lands, 2b 0/8     CP_ME_INIT is not the cause. The 3-dword shift
#                             is, and the ring's end pointer has to go back to
#                             11 exactly before the ME question can be asked.
#   witness missing           the indirect buffer does not execute at arm time.
#                             Then b353's EXECUTED line was the packet, not the
#                             buffer, and the IB-at-arm question comes first.
#
# The b350 drain probe still runs after and is unchanged.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b354}"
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
grep -a "b354\|b350 run\|C3S: rewind\|C3D: 2b\|C3Y: 2c\|C2: ME unhalt" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- me_init + drain probe from the ring ---"
grep -a "b354\|b350 run\|C3S: rewind\|C3D: 2b\|C3Y: 2c\|C2: ME unhalt" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
