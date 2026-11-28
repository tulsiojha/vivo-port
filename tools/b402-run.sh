# b402: can the FS read on-chip constant RAM at all?
#
# b401 result: 0x00ffffff UNIFORM over all 4,096 dwords -- fences 4/4,
# changed 4097, outside 0, 1,130,496 samples. Byte 3 went 0xff -> 0x00 on every
# pixel, so the constant move COMMITS, writes its destination, and returns ZERO.
# It is not a no-op; b400s stale-value reading is retired with it.
#
# A zero is only possible if the read lands where nothing was written. The
# constant RAM is 1,024 dwords and the only nonzero entries in it are the VSs
# c0..c3 at 0..15 and the FSs c0..c3 at 512..527. A read at the FSs declared
# base of 128 (dword 512) cannot be zero -- and DST_OFF 0, 64 and 256 have all
# been measured.
#
# So point the base at entry 0 and change nothing else. The FS then reads the
# VSs c0 = (0.5, 0.5, 0.0, 1.0), data this driver put in that RAM itself. The
# base moves in BOTH places that name it -- SP_FS_OBJ_OFFSET.CONSTOBJECTOFFSET
# (bits 16:24, "on chip RAM, 128bit aligned") and
# HLSQ_FS_CONTROL.CONSTSTARTOFFSET -- because two different statements about
# one object is a defect on its face.
#
# PRE-REGISTERED, byte 3 = r0.w = c0.x of the VS
#
#   0x80 / 0x7f  the FS read entry 0. The read path works and the base field is
#                live; what is invisible is the FSs OWN upload at entry 128.
#                Next: upload at DST_OFF 0 with the base at 0 -- 0x40 there
#                means the upload lands and the 512/128 arithmetic was wrong.
#   0x00         the FS returns zero even for data known to be in RAM. The base
#                is not the fault and neither is the placement. Next suspects:
#                HLSQ_FS_CONTROL CONSTLENGTH/CONSTSTARTOFFSET, CONSTFOOTPRINT,
#                and HLSQ_CONST_FSPRESV_RANGE, which this driver never writes.
#   0x40         it read the FSs own c0 with a base of 0: a contradiction, and
#                its own branch.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b402}"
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

SHOW='b402 FS constant base\|b402 row\|b402 NOT UNIFORM\|b402 THE FS READS ENTRY 0\|b402 STILL ZERO\|b402 CONTRADICTION\|b402 BYTE 3\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b402-preflight.strings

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
    if ! grep -q "b402 FS constant base" "$dump"; then
        echo "!! $img does NOT carry the b402 strings -- stale package."
        echo "   Check the kernel was actually recompiled: the object must be newer"
        echo "   than xnu/iokit/Kernel/arm/OP2GPU8916.cpp (b336 flashed as b335)."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b402-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b402 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b402, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b402-b1.img; then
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
