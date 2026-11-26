#!/bin/bash
# b326: two variables the source says are wrong, one rung each.
#
# b325 put the VFD group in every step (2c had left VFD_CONTROL_0 at 0, i.e.
# zero fetch and zero decode instructions -- fd3: "hw doesn't like to be
# configured for zero vbo's"). Both boots: fences 3/3, changed 0, every step and
# the page draw. So the fetch block was accepted, did not wedge the pipe, and
# was not the gap. That is now base state, not a rung.
#
# While writing it up, two things in the draw path turned out to be provably
# wrong rather than merely untested:
#
#   1. PC_PRIM_VTX_CNTL (0x21ec) is not a primtype register. a3xx.xml:
#      STRIDE_IN_VPC 0:4, POLYMODE_FRONT_PTYPE 5:7, POLYMODE_BACK_PTYPE 8:10,
#      POLYMODE_ENABLE 12, PRIMITIVE_RESTART 20, PROVOKING_VTX_LAST 25,
#      PSIZE 26. 2c writes 9, which is STRIDE_IN_VPC = 9 and nothing else, and
#      never sets PROVOKING_VTX_LAST (bit 25) at all. 2c's comment claims
#      "PRIMTYPE uses the same enum as VGT_DRAW_INITIATOR" -- there is no
#      PRIMTYPE field in this register.
#
#   2. The initiator's PRIM_TYPE is 9. fd3's primtypes[] table maps
#      PIPE_PRIM_POINTS to DI_PT_POINTLIST and only ever sends 9 as
#      DI_PT_POINTLIST_PSIZE -- the variant that takes the point size from the
#      vertex. If 9 is that variant here, the size comes from PSIZEREGID, which
#      SP_VS_PARAM_REG sets to r0, which kIr3CopyConst fills from c0: x is
#      -0.96875. A negative size clamps to the minimum, the minimum is 1/16 px,
#      and a sub-pixel point covers nothing. Same signature as
#      GRAS_SU_POINT_MINMAX's 0x0010, from a different register.
#
# The enum's numeric value has not been read from source, so rung 1 tests it
# instead of assuming it: 1 is POINTLIST in every table this project can read,
# but "every table" is not the enum definition.
#
# Rungs, one variable each, against a control that is b325's step 2 in
# substance (all previously-neutral state, initiator 9, PC_PRIM 9):
#
#   0  initiator 9, PC_PRIM 9 (2c's)      the control -- b325 says this is 0
#   1  initiator 1, PC_PRIM 9             is 9 the wrong primtype?
#   2  initiator 9, PC_PRIM (1 << 25)     is PC_PRIM_VTX_CNTL the blocker?
#
# Read it as:
#
#   step 1 changed > 0   the initiator was POINTLIST_PSIZE and the point size
#                        was coming from a negative register. The draw packet
#                        has been wrong since 2d.
#   step 2 changed > 0   STRIDE_IN_VPC 9 was blocking the VPC, and the fix is
#                        fd3's value.
#   all three 0          neither. Then the draw packet and the PC are clean and
#                        the remaining candidate is the SP binding, which needs
#                        a read-back (only 2b writes 0x22c4/0x22df, and 2e
#                        cannot run unless 2b landed 8/8 -- so a read-back, not
#                        another write).
#   any step 2/3         that rung stopped the pipe; the missing fence names
#                        state vs draw.
#   canary MISSING       nothing below it means anything.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b326}"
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
        # e000404f (write) and e00002ed (read) both clear with a bootloader
        # restart; a plain retry does not.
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
grep -a "GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- GPU lines from the ring ---"
grep -a "GPU8916" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
