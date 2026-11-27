#!/bin/bash
# b367: two questions, neither of which touches the draw stream.
#
# 1. THE WITNESS WAS BLIND WHERE THE FAULT IS.
#
#    b346 OR'd RBBM_STATUS bits 15..18 -- VBIF, TSE, RAS, RB. Those are the
#    back of the pipe. A primitive that is never assembled never reaches them,
#    so "pipe_busy_or == 0" cannot separate "the RB is misconfigured" from "the
#    primitive died at PC or VFD", and the second is upstream of everything
#    b361..b366 tested.
#
#    The bits that say whether the primitive was ever built are PC_DCALL(19),
#    PC_VSD(20), VFD(21), VPC(22), SP(24), HLSQ(29) and GPU_BUSY(31). Not one
#    has ever been sampled. The ladder draws 65,536 points, which is hundreds
#    of microseconds of real work, so 400 samples inside it cannot miss a block
#    that ran.
#
#      GPU_BUSY(31) never set      RBBM_STATUS is not a usable witness on this
#                                  part; every reading below it is withdrawn.
#      VFD/VPC/PC/HLSQ/SP set,
#      RB/TSE/RAS clear            the front end runs and the primitive dies
#                                  between VPC and GRAS -- GRAS_SC / GRAS_SU.
#      everything set              the whole pipe runs, RB included, so
#                                  `changed 0` is the RB's write path, not a
#                                  missing primitive.
#      only CP bits (0,1,2,14,31)  the CP accepts the draw and nothing behind
#                                  it starts -- the CP-to-VFD handover.
#
# 2. b366's CONTROL FAILED AND THAT IS UNEXPLAINED.
#
#    A type-0 write to CP_SCRATCH_REG0 at dword 98 of a running ring left the
#    register at 0, while all four packets behind it in the same submission
#    landed and the fences came back 4/4. The same register written from dword
#    0 of a fresh ring (C2, 0xc0ffee01) and from an indirect buffer (C3,
#    0xc3ffee03) both land. So address, encoding and CPU readback are all
#    proven and the only variable left is position -- and this file already
#    records the mechanism: after a fetch restart the first packet can be
#    consumed without executing (the b313 note in op2_gpu_ring_append, which is
#    why every stream here is built primer-first).
#
#    One submission settles it: write SCRATCH_REG1 first and SCRATCH_REG0
#    second, then read both. Two passes with the positions exchanged, so the
#    answer does not depend on which register is which.
#
#      pass 0 REG1=0xdead0001, REG0=0xa5a50002   both packets ran; the
#                                                first-packet story is wrong.
#      pass 0 REG1=0,          REG0=0xa5a50002   the first packet of a mid-ring
#      pass 1 REG0=0xa5a50002, REG1=0xcafe0002   submission is not executed.
#                                                b366's control is explained
#                                                and primer-first is what has
#                                                been protecting every other
#                                                stream in this file.
#      both 0 in both passes                     scratch writes from this
#                                                position never land; b366's
#                                                control was measuring the
#                                                ring, and only its three 3D
#                                                results stand.
#
# Two boots must agree.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b367}"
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

echo "    --- b367 scratch position, and the full-width witness ---"
grep -a "b367\|step 0/\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- b367 scratch position, and the full-width witness, from the ring ---"
grep -a "b367\|step 0/\|page draw into\|PAGE CONFIRMED" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
