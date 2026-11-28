# b404: CONSTFOOTPRINT = constlen + 1, the last difference from fd3
#
# b400: the FS COMPLETES a program containing a constant-source instruction
#       (0xffffff00 uniform; the immediates after the read executed).
# b401: the constant move COMMITS and returns ZERO (0x00ffffff uniform, byte 3
#       went 0xff -> 0x00 on every pixel).
# b402: base 0 gave the same store -- and the base it changed never reached the
#       draw, because drawState() rewrites HLSQ_FS_CONTROL itself.
# b403: re-uploading the const block next to the draw WEDGED the draw
#       (fences 3/4, sample counter 0, target untouched). Removed.
#
# Every explanation has now been measured away except one field:
#
#   instruction encoding   derived three times from ir3-cat1.xml and
#                          ir3-common.xml #reg-const (SWIZ 0:1, CONST 2:10)
#   upload placement       DST_OFF 0, 64, 256 (b397-b399)
#   constant base          base 128 and base 0 (b401, b402)
#   the read commits       b401: byte 3 0xff -> 0x00
#   the FS aborts          b400: the immediates after the read execute
#   CONSTMODE              fd3 uses 1 only above 256 combined constlen; ours 8
#
# fd3_program.c writes A3XX_SP_FS_CTRL_REG1_CONSTFOOTPRINT(MAX2(constlen+1, 0)).
# This driver has written constlen - 1 since b343: 3 where fd3 writes 5. A read
# outside a footprint the SP believes in can return zero without faulting,
# which is exactly what b401 measured.
#
# One field, both stages (the VS writes it too and fd3 writes constlen+1 there).
#
# PRE-REGISTERED, byte 3 = r0.w = c0.x = 0.25 = 0x40
#
#   0x40  c0.x ARRIVED. The footprint was the fault; the constant path is
#         closed and the FS stores a value it read.
#   0x00  still zero with every field matching fd3. The remaining possibility
#         is that CP_LOAD_STATE writes nothing at all -- the state-2b fences
#         only prove the CP accepted the packets, and the shader upload has
#         never been proven either because the FS fetches from GMEM. Next:
#         INSTRBUFFERMODE CACHE, so the upload itself becomes the instrument.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b404}"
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

SHOW='b404 FS CONSTFOOTPRINT\|b404 row\|b404 NOT UNIFORM\|b404 THE CONSTANTS\|b404 STILL ZERO\|b404 BYTE 3\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b404-preflight.strings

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
    if ! grep -q "b404 FS CONSTFOOTPRINT" "$dump"; then
        echo "!! $img does NOT carry the b404 strings -- stale package."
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

if ! preflight out/b404-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b404 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b404, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b404-b1.img; then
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
