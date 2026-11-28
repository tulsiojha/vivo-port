# b398: is the FS constant upload in the wrong half of the shared file?
#
# b398 ran mov r0.<c> <- c0.<c> on the FS own page -- the same page, the same
# offset, the same submission that had just produced 0xffffffff over all 4,096
# target dwords with four immediate moves of 1.0 -- and stored 0x00ff0000
# again, 4+4 with a 32-byte period, i.e. the register-file pattern. So the FS
# does execute this page (b396), and it is the CONSTANT FETCH that stops it.
#
# The upload is the suspect and fd3 says why. fd3_emit_const writes
# CP_LOAD_STATE_0_DST_OFF(regid / 2) with debug_assert(regid % 4 == 0), and for
# the fragment stage regid starts at 128 -- which is exactly why
# SP_FS_OBJ_OFFSET.CONSTOBJECTOFFSET and HLSQ_FS_CONTROL.CONSTSTARTOFFSET are
# both 128 in fd3 and in this driver. The constant file is shared: VS vec4
# 0..127, FS vec4 128..255.
#
# This driver took the two 128s and then uploaded at DST_OFF 0, into the VSs
# half. The VS never noticed because its regid is 0 either way. The FS read RAM
# nobody wrote.
#
# One variable: DST_OFF 0 -> 64 (= 128 vec4 = 512 dwords = 256 units of two
# dwords). Program, pages, submission and the constants themselves are b398s.
#
# PRE-REGISTERED READINGS
#
#   uniform, one of {0xffbf8040, 0x4080bfff, 0xff40bf80, 0xff4080bf}
#       c0 ARRIVES, and the value names the byte order. The constant file was
#       the last thing between this driver and a shader-authored pixel.
#   uniform 0x00000000
#       the upload lands where the FS reads zero: DST_OFF 64 is not it either,
#       and CONSTOBJECTOFFSET is the next field.
#   0x00ff0000, not uniform, or fences < 4/4
#       the FS still does not complete the fetch. Discard.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b398}"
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

SHOW='b398 FS constant upload DST_OFF\|b398 row\|UNIFORM 0x\|NOT UNIFORM\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b398-preflight.strings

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
    if ! grep -q "b398 FS constant upload DST_OFF" "$dump"; then
        echo "!! $img does NOT carry the b398 strings -- stale package."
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

if ! preflight out/b398-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b398 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b398, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b398-b1.img; then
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
