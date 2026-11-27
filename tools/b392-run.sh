#!/bin/bash
# b392: is the RB reading the fragment shader's output register at all?
#
# b391 settled coverage by measurement. 512 points and 1,024 points BOTH write
# 4,097 dwords -- the whole 64x64 target -- with the same 32-byte period and
# row 40 identical to row 0. So the store is PER PIXEL, the surface is filled
# correctly, and coverage, addressing, BUF_BASE packing, pitch and tile mode
# are all right for the fourth boot running.
#
# That leaves the VALUE, and only the value. It is invariant under two very
# different fragment constants:
#
#     kFsConst (1.0, 0.0, 0.0, 1.0)      -> stored 0x00ff0000
#     kFsConst (0.25, 0.5, 0.75, 1.0)    -> stored 0x00ff0000, byte-identical
#
# No format conversion, ROP or channel permutation of a CONSTANT shader input
# can produce two different values in an 8-pixel pattern, so the author is not
# the shader's data. The untested half is whether the store is connected to the
# shader's output register AT ALL.
#
# SP_FS_MRT[0] (0x22f0) is `REGID low=0 high=7, type=a3xx_regid`
# (a3xx.xml:1451-1457). This driver writes 0 = regid(0,0) = r0, and the
# fragment shader is `mov r0.{x,y,z,w} <- c0.{x,y,z,w}`. b392 writes
# 4 = regid(1,0) = r1 -- a register nothing writes.
#
# PRE-REGISTERED READINGS
#
#   still 00ff0000 x4, 00000000 x4, changed 4097
#       the RB is NOT reading SP_FS_MRT[0]. The stored value is produced
#       inside the RB and no shader work will reach it. Next place to look is
#       the RB's own store path, not the SP.
#   the value changes, or the target goes uniform
#       the RB IS reading the output register, so r0 is what it stores -- and
#       r0 does not hold c0. The fault moves to the FS constant file
#       (CP_LOAD_STATE base, HLSQ_FS_CONST base 128, CONSTLEN), which is a much
#       smaller place than the RB.
#   nothing written / fences < 4/4
#       discard: the submission did not retire, and b386/b391 are the
#       comparison, not this boot.
#
# One field: A306_D4_MRT0_REGID 4 (was a literal 0).
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b392}"
LIVE_SECS="${2:-30}"
RING_SECS="${3:-70}"
RECOVERY="out/recovery-b1.img"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

recover() {
    local attempt
    echo "=== recovery: if fastboot is reachable, flash the safe image ==="
    for attempt in 1 2 3; do
        if wait_fastboot 40; then
            if fb fastboot flash boot "$RECOVERY" >/tmp/flash-rec.log 2>&1; then
                fb fastboot reboot >/dev/null 2>&1
                echo "    RECOVERED - safe image (op2_gpu=0) flashed and booted"
                return 0
            fi
        fi
        echo "    recovery attempt ${attempt}: no fastboot"
        sleep 3
    done
    echo "    (device left as-is; the ladder is off, so there is no second"
    echo "     submission to guard against)"
    return 0
}
trap recover EXIT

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

SHOW='b392 SP_FS_MRT\|b392 row\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b392-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   The first b391 attempt shipped the default op2_gpu=1, booted stage A"
        echo "   only, and produced zero C3Y lines in 100 s of capture. Rebuild with:"
        echo "     BASE_CMDLINE=\"... op2_gpu=6143\" MAXBOOT1=300 DEADLINE1=280 ./tools/mkimages.sh"
        bad=1
    fi
    if ! grep -q "b392" "$dump"; then
        echo "!! $img does NOT carry the b392 strings -- stale package."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b392-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b392 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b392, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b392-b1.img; then
    echo "!! could not flash - NOT capturing (a stale ring would lie)"; exit 2
fi
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"

echo "    --- boot 1: the pre-registration, then the verdict ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /'

echo "=== boot 2: ring replay, capture ${RING_SECS}s from the same port ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"

echo "    --- boot 2: the same lines, from the replay ---"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
