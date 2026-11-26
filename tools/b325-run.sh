#!/bin/bash
# b325: the VFD group -- the one block 2c explicitly configured as zero.
#
# b324 closed 2e as a negative: the draw retires (CACHE_FLUSH before F2 means
# 3/3 is the pipe, not the CP) and five 64 KiB targets plus the status page are
# all untouched. No fragment reaches the RB. The next question was "why does a
# draw that retires produce no primitive", and the answer was in our own code,
# not in another register:
#
#   drawState() writes 0x2240 = 0 and 0x2242..0x2245 = 0
#
# Read against a3xx.xml, 0x2240 is VFD_CONTROL_0, so that is
#
#   TOTALATTRTOVS 0, PACKETSIZE 0, STRMDECINSTRCNT 0, STRMFETCHINSTRCNT 0
#
# i.e. a vertex-fetch block with zero fetch instructions and zero decode
# instructions. 0x2241 (VFD_CONTROL_1), 0x2246 (VFD_FETCH 0), 0x2266
# (VFD_DECODE 0) and 0x227e (VFD_VS_THREADING_THRESHOLD) were never written at
# all. fd3 emits every one of them per draw -- and when the shader takes no
# attributes, it emits a const-fill fetch anyway, with this comment
# (fd3_emit.c:462):
#
#   "hw doesn't like to be configured for zero vbo's, it seems"
#
# So the configuration this driver has been drawing with since 2c is the one
# configuration freedreno documents the hardware as not liking, and a VFD with
# nothing to fetch is a vertex shader that is never given a vertex -- which
# retires without a fault, exactly as observed.
#
# Note what this boot does NOT change: SP_VS_CTRL_REG0/1 and SP_VS_LENGTH.
# 2b writes them, and 2e cannot run unless 2b landed 8/8 and 2c landed 4/4 in
# the same boot, so those registers hold 5 instructions at draw time. The
# "LENGTH = 0" hypothesis in docs/08 is therefore already falsified by the
# call graph, and this boot does not spend itself on it.
#
# Predictions, in order of what each would mean:
#
#   step 0: fences 3/3, changed > 0     the VFD was the gap. Where it landed
#                                       names the viewport mapping too.
#   step 0: fences 3/3, changed 0      the VFD group is not sufficient. Next
#                                       is the SP binding read-back, then VPC.
#   step 0: fences 2/3                 the VFD group stopped the pipe. The
#                                       sub-packet is named by dropping
#                                       CONTROL/FETCH/DECODE one at a time --
#                                       F1 missing means state, not draw.
#   canary MISSING                     nothing below it means anything.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b325}"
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
