#!/bin/bash
# b351: what aboot left behind -- the reference configuration on the hardware.
#
# The boot splash on this phone was rendered by this GPU. So before the first
# pipe-window write of a boot there is a configuration in the register file
# that demonstrably drives the 3D pipe to completion, and this driver has never
# looked at it: every value since stage B came from fd3 or mainline, and no draw
# has ever completed.
#
# b349 showed the first draw is accepted and never leaves the pipe (the second
# draw blocks at the draw packet, and the vertex count is not the variable).
# b350 showed SP_VS_CTRL_REG1.INITIALOUTSTANDING -- 0 where fd3 puts total_in --
# was not the reason. Static comparison against fd3 is now exhausted: the 3D
# state, the shader bytes, OBJ_START/OBJ_OFFSET, CP_LOAD_STATE encoding, the
# RB mode, the VFD/VPC/SP/HLSQ fields all match, field for field.
#
# So the next evidence is not another register from a reference driver, it is
# the reference *configuration* that is already on this silicon.
#
# hwInit now dumps two ranges before touching anything:
#
#   0x0c00..0x0cff   RB / GRAS register block (below the pipe window)
#   0x2000..0x22ff   PC, VFD, SP, VPC, HLSQ -- the 3D block proper
#
# Reads only. The 0x2000 range is last and ascending because the one thing known
# to reset this SoC is touching the pipe window with the wrong clock; if that
# happens the last complete line names the register that did it, and "reads of
# the pipe window are unsafe" becomes a fact instead of a guess.
#
# Read it as:
#
#   dump complete     all 1,024 dwords read. Compare against what the driver
#                     writes: the interesting registers are the non-zero ones
#                     this driver never writes at all -- a block enable, a
#                     power or thread control, a threshold.
#   dump stops at N   the read at 0xN reset the SoC. That register is never
#                     touched from the CPU again, and the range resumes above
#                     it next boot.
#
# The rest of the boot is unchanged from b350, so the drain probe still reports
# whether the pipe completes.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b351}"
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

echo "    --- dump + GPU lines seen live ---"
grep -a "b351 dump\|GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -50

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- dump lines from the ring ---"
grep -a "b351 dump" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -50
echo "done"
