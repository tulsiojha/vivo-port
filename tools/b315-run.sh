#!/bin/bash
# b315: C3 step 2d -- the first draw, into system memory.
#
# 2c proved the register file accepts a draw configuration. A fence cannot say
# whether the 3D pipe did anything with it, because a fence is a CP_MEM_WRITE:
# it reports the CP, not the pipe. So 2d issues CP_DRAW_INDX for one point and
# then looks for the pixel in memory.
#
# op2_gpu=4095 = b314's 2047 + 2048 (bit 11, OP2_GPU_FLAG_POINT). Everything
# below it is unchanged, so this boot's 2b/2c lines are directly comparable to
# b314's.
#
# What to read, in this order:
#
#   C3P: submitting N dwords (draw, target 0x........)
#   C3P: groups 4/4 g1=.. g2=.. pre=.. post=..
#   C3P: target changed M of 16384 dwords
#   C3P: first at dw ...
#   C3P: RED at dw 2080 = row 32 col 32   <- the goal
#
# The four outcomes this boot can produce, and what each one means:
#
#   4/4 + RED at dw 2080
#       The pipe rendered, the address was raw (as freedreno's linear path
#       writes it), and BUF_INFO/pitch/format are right. 2d closes.
#
#   4/4 + changed dwords at some other offset, one of them RED
#       The pipe rendered, but RB_MRT[0].BUF_BASE is not a raw address. The
#       offset names the encoding: dw N for address A means A >> 1 (the
#       (addr >> 5) << 4 packing in a3xx.xml), and the fix is one shift.
#
#   4/4 + nothing changed
#       The draw retired and produced nothing. The CP is fine; the suspects in
#       order are the target (BUF_INFO/ENABLE_GMEM), the fragment stage
#       (SP_FS_MRT[0] had never been set before this boot), the shader upload,
#       and last the missing CACHE_FLUSH/HLSQ_FLUSH event before the draw --
#       last because testing it risks a wedge and would make a null result
#       ambiguous. HW_FAULT and RBBM's busy bits in the same log narrow it.
#
#   pre landed, post did not
#       CP_DRAW_INDX itself stopped the pipe -- a draw needs something the
#       state groups did not give it, and the pre-draw fence proves the state
#       writes were not the cause.
#
# Flash verification matters: a failed flash that is not retried leaves boot 2
# replaying the previous boot's ramoops ring, which reads like a result. So a
# failed flash is retried, and a boot whose flash failed is not captured.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b315}"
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
        sleep 6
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
