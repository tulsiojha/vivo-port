#!/bin/bash
# b305: stage C3 step 2b -- SP/HLSQ config via CP type-0, then the uploads.
#
# The order is the whole point, and b298 got it wrong: CP_LOAD_STATE's
# destination is derived from SP_VS_LENGTH / SP_VS_OBJ_OFFSET, so uploading
# before configuring them tells HLSQ to store a program in a zero-length
# buffer. freedreno's order (fd3_program.c:420) is the opposite: every SP/HLSQ
# register is set first, then emit_shader().
#
# The config registers are in the PIPE window (dwords 0x2200-0x22ff), which
# reset the SoC when the CPU touched them in b296/b297, so they are written as
# CP type-0 packets. That means this boot tests two mechanisms at once, which
# is why there are eight fences rather than four: one lands before the pipe is
# touched, three bracket the config groups, and four bracket the uploads. The
# first missing fence names the group that stopped the CP.
#
#   0 alive    - ring still executing, before any pipe access
#   1 hlsqctl  - HLSQ_CONTROL_0..3 accepted
#   2 vsfs     - HLSQ_VS/FS_CONTROL accepted
#   3 spcfg    - SP_SP_CTRL, SP_VS/FS_CTRL, OBJ_OFFSET, LENGTH accepted
#   4 vssh     - vertex program uploaded
#   5 vsc      - vertex constants uploaded
#   6 fssh     - fragment program uploaded
#   7 fsc      - fragment constants uploaded
#
# op2_gpu=1023 = ON|TUNE|VBIF|TZ|SEC|CB|RING|IB|PIPE|STATE.
#
# Flash verification matters here: b300 boot 1 failed to flash with e000404f,
# the script carried on, and boot 2 then replayed the PREVIOUS boot's ramoops
# ring -- which looked like a result but was b299's data. So a failed flash is
# now retried, and a boot whose flash failed is not captured at all.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b305}"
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
