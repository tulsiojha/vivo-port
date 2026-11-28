# b401: the constant read LAST, into a byte an immediate just set to 0xff
#
# b400 result: `mov r0.x, c0.x` first, three `mov r0.<yzw>, 1.0` after it,
# stored 0xffffff00 UNIFORMLY over all 4,096 dwords -- fences 4/4, changed 4097,
# outside 0, 1,130,496 samples. So the FS COMPLETES a program containing a
# constant-source instruction: the immediates after it executed and reached end.
# "The FS aborts on a constant read" is dead.
#
# What b400 cannot say is whether the read WROTE ZERO or wrote NOTHING: its only
# non-0xff byte was byte 0, the read's own destination and the one byte no
# immediate had written, and the stale r0.x is 0x00 (b397-b399's patterns both
# had byte 0 = 0x00). Both readings give 0xffffff00.
#
# So order the program the other way: write all four bytes with immediates
# (b396s exact control), then make the LAST instruction the constant read, into
# r0.w -- the byte that was 0xff one instruction earlier.
#
#   mov r0.x, 1.0
#   mov r0.y, 1.0
#   mov r0.z, 1.0
#   mov r0.w, c0.x     <-- the read under test
#   end
#
# The source is c0.x (0.25 = 0x40), not c0.w (1.0, indistinguishable from "wrote
# nothing"). DST is r0.w = byte 3 of the stored dword, the W/alpha slot under
# every channel order, so this test assumes no byte order.
#
# PRE-REGISTERED, one dword
#
#   0xffffffff  byte 3 still 0xff: the constant move WRITES NOTHING. It is a
#               no-op and every constant experiment since b343 read the register
#               file. Only const-path field differing from fd3: CONSTFOOTPRINT
#               (we write 3, fd3 writes constlen+1 = 5).
#   0x00ffffff  byte 3 went 0x00: the move COMMITS and reads zero. The fault is
#               where the FS reads -- DST_OFF 256 (dword 512) against
#               CONSTOBJECTOFFSET 128 vec4 (dword 512).
#   0x40ffffff  byte 3 became 0x40: c0.x ARRIVED, the constant path works.
#   not uniform the four immediates did not all land.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b401}"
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

SHOW='b401 FS program\|b401 row\|b401 NOT UNIFORM\|b401 THE CONSTANT MOVE WRITES NOTHING\|b401 THE CONSTANT MOVE READ ZERO\|b401 THE CONSTANT ARRIVED\|b401 BYTE 3\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b401-preflight.strings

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
    if ! grep -q "b401 FS program" "$dump"; then
        echo "!! $img does NOT carry the b401 strings -- stale package."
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

if ! preflight out/b401-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b401 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b401, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b401-b1.img; then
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
