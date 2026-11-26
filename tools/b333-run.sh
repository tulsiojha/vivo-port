#!/bin/bash
# b333: three regid fields that should hold "no register" were pointing at r0.
#
# b331/b332 narrowed the hang to the vertex path: with VFD_INDEX_MAX at the true
# bounds the pipe takes the draw and never finishes (fences 2/3,
# me=0x20000000), and PC_PRIM_VTX_CNTL = 0x240 did not change that.
#
# Two measurements that needed no boot then cleared the rest:
#
# 1. The shader is encoded correctly. Decoded against src/freedreno/isa/
#    ir3-cat1.xml and ir3-cat0.xml: DST_TYPE 46:48 = 1 (f32), SRC_TYPE 50:52 =
#    1, the mov-const form at 53:54 = 01, DST 32:39 = 0, SRC 0:10 = 0 (c0.x);
#    and the fifth instruction has OPC 55:58 = 0110 = 6 = OPC_END, OPC_HI 49:51
#    = 000. So it is mov.f32f32 r0.<c>, c0.<c> x4 then end, five instructions,
#    which is exactly what SP_VS_LENGTH and HLSQ_VS_INSTRLENGTH say. "The SP
#    never reaches end because the encoding is wrong" is dead.
#
# 2. The VFD group differs from fd3 in exactly three fields, all the same kind:
#
#      regid(num, comp) = (num << 2) | (comp & 3)      instr-a3xx.h:489
#      regid(63, 0)     = 0xFC                        INVALID_REG
#
#      VFD_CONTROL_1.REGID4VTX        16:23  fd3 0xFC  ours 0x00
#      VFD_CONTROL_1.REGID4INST       24:31  fd3 0xFC  ours 0x00
#      VFD_VS_THREADING.REGID_VTXCNT   8:15  fd3 0xFC  ours 0x00
#
#    regid(0,0) is r0.x -- the register this vertex shader writes as its clip
#    position (the only thing it writes). So the group told the VFD to deliver
#    the vertex id, the instance id and the vertex count into r0: three writers
#    on the shader's own output, for a shader that declares no inputs. fd3 fills
#    all three with INVALID_REG, and the contrast is what makes it credible --
#    VFD_DECODE(0).REGID is 0 in fd3 too, deliberately, because the const-fill
#    attribute is meant to land in r0. The sentinel belongs to the sysvals.
#
# Everything else in the group already matched fd3 field for field (CONTROL_0,
# FETCH, DECODE, REGID_THRESHOLD).
#
# b333 fixes the three fields and changes nothing else: VFD_INDEX_MAX stays 0 so
# the pipe stays engaged, PC_PRIM_VTX_CNTL stays 0x240, one flush event.
#
# Read it as:
#
#   pipe finishes, VS fires, pixel appears   the sysval regids were the blocker.
#                                           The vertex stage runs, and 2e is a
#                                           solved state bug.
#   pipe finishes, VS silent                the sysvals were not it, but the pipe
#                                           is no longer wedged: the fetch or the
#                                           SP dispatch is next.
#   pipe still wedged (2/3, me=BUSY)        the hang survives every field-level
#                                           difference from the reference, so the
#                                           next question is structural: what the
#                                           PC needs before it dispatches at all.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b333}"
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
