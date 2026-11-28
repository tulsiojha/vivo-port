# b406: DST_OFF is stage-relative -- the FS constant upload has been outside
#       its own footprint since b398
#
# b400: the FS COMPLETES a program containing a constant-source instruction.
# b401: the constant move COMMITS and returns ZERO (byte 3 0xff -> 0x00).
# b402: base 0 gave the same store (and the base it changed never reached the
#       draw, because drawState() rewrote HLSQ_FS_CONTROL itself).
# b403: re-uploading the const block next to the draw WEDGED the draw.
# b404: CONSTFOOTPRINT 3 -> 5, fences 4/4, still 0x00ffffff.
# b405: FS_CTRL0 to CACHE mode with a DIFFERENT program in block 6 -> still
#       0x00ffffff, the page program. Retired as uninformative: fd3_program.c:486
#       shows BUFFER is the mode that uploads and executes the instruction
#       buffer, and CACHE is the mode that fetches from OBJ_START -- the reverse
#       of what b405 assumed. In either mode the FS reaches the page copy.
#
# Reading fd3 for that turned up the actual fault in the neighbouring field:
#
#   fd3_emit_const writes DST_OFF(regid / 2), and ir3_const.h:47 asserts
#   regid + sizedwords <= v->constlen * 4.
#
#   constlen is in vec4 and this FS has constlen 4, so regid is bounded by 16
#   DWORDS. regid is STAGE-RELATIVE: the SP adds CONSTOBJECTOFFSET (128 vec4)
#   itself to find the window in the shared constant RAM. That is how fd3 can
#   upload both stages at DST_OFF 0 and still keep them apart.
#
#   This driver has uploaded the FS constant block at DST_OFF 256 since b398 --
#   dword 512 of a 16-dword window. The write lands outside the footprint,
#   nothing the FS reads is ever written, and unwritten constant RAM reads
#   zero. b401 measured exactly that.
#
#   b397 and b399 "excluded" DST_OFF 0 and 256, but both ran the all-constant
#   program, which does not execute (they stored the register file, not a
#   colour). Placement was never tested against a running FS.
#
# One variable: A306_FS_CONST_DSTOFF 256 -> 0. b405 s instrumentation is
# reverted (BUFFER mode, same program in block 6 as on the page).
#
# PRE-REGISTERED, byte 3 = r0.w = c0.x = 0.25 = 0x40
#
#   0x40ffffff  c0.x ARRIVED. DST_OFF was the fault; the constant path is
#               closed and the FS stores a value it read.
#   0x00ffffff  still zero with the upload inside the footprint: type
#               CONSTANTS does not deliver on this part. Next instrument is
#               the VS s constants, which the geometry depends on.
#   0xffffffff  byte 3 was never written: the read is a no-op here and b401 s
#               reading has to be re-examined.
#   other       the FS read a constant, but not c0.x: base and offset name
#   uniform     different entries, and the value says which one it reached.
#   not         the stale register-file shape: the FS did not execute this
#   uniform     program and the constant question is not being asked.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b406}"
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

SHOW='b406 FS constant DST_OFF\|b406 row\|b406 c0.x ARRIVED\|b406 STILL ZERO\|b406 THE READ IS A\|b406 A CONSTANT ARRIVED\|b406 NOT UNIFORM\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b406-preflight.strings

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
    if ! grep -q "b406 FS constant DST_OFF" "$dump"; then
        echo "!! $img does NOT carry the b406 strings -- stale package."
        echo "   Check the kernel was actually recompiled: the object must be newer"
        echo "   than xnu/iokit/Kernel/arm/OP2GPU8916.cpp (b336 flashed as b335)."
        bad=1
    fi
    if ! grep -q "b406 c0.x ARRIVED" "$dump"; then
        echo "!! $img carries the banner but NOT the verdict strings -- the"
        echo "   verdict block did not compile into this kernel."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b406-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b406 banner+verdicts all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b406, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b406-b1.img; then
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
