# b408: has ANY CP_LOAD_STATE on this part ever been executed?
#
# b400: the FS completes a constant-source instruction.
# b401: the move commits and returns ZERO (byte 3 0xff -> 0x00).
# b402: base 0, but the base never reached the draw (drawState wrote 128).
# b403: re-uploading the const block next to the draw wedged the draw.
# b404: CONSTFOOTPRINT 3 -> 5, still 0x00ffffff.
# b405: CACHE mode with differing copies -> the page program. Retired:
#       fd3_program.c:486 shows BUFFER uploads and executes the instruction
#       buffer, CACHE fetches from OBJ_START -- the reverse of the premise.
# b406: DST_OFF 0 with base 128 -> 0x00ffffff, byte for byte b404 with 256.
# b407: base 0, both registers agreeing -> 0x00ffffff. The FS returned zero
#       for the VS s own c0 at entry 0, so constant RAM is empty from BOTH
#       stages, not just the FS s window.
#
# b406 and b407 could not separate "the read is dead" from "the upload never
# lands", because the page and block 6 held the SAME program in both. b405
# made them differ but used CACHE mode, which fetches from OBJ_START and so
# cannot see the upload either.
#
# This boot differs the copies in the mode fd3 actually uses:
#
#   page       kIr3FsProbe   -> 0x00ffffff
#   block 6    kIr3MovOne    -> 0xffffffff
#   FS_CTRL0   BUFFER (bit 1 = 1), SHADEROBJOFFSET 0, DST_OFF 0
#
# The program reads no constants, so base and DST_OFF are irrelevant here and
# are left at fd3 s values.
#
# PRE-REGISTERED
#
#   0xffffffff  CP_LOAD_STATE WORKS. The FS executed the uploaded copy, so
#               the upload lands and BUFFER mode executes it. The constant
#               fault is then specific to type CONSTANTS, and the next step is
#               the packet difference between type 0 and type 1.
#   0x00ffffff  NO UPLOAD HAS EVER BEEN EXECUTED. Either the SP fetches from
#               OBJ_START whatever INSTRBUFFERMODE says, or the upload does
#               not land. Both mean no CP_LOAD_STATE since b343 delivered
#               anything and the FS has run from GMEM every time.
#               Discriminator: SHADEROBJOFFSET 123, fd3 s BUFFER value.
#   other       the buffer was executed, but not where this driver points the
#   uniform     SP: SHADEROBJOFFSET 0 and DST_OFF 0 disagree about the start.
#   not         no program executed at all -- the register file again.
#   uniform
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b408}"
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

SHOW='b408 BUFFER mode\|b408 row\|b408 CP_LOAD_STATE WORKS\|b408 NO UPLOAD HAS EVER\|b408 EXECUTED SOMETHING\|b408 NOT UNIFORM\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b408-preflight.strings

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
    if ! grep -q "b408 BUFFER mode" "$dump"; then
        echo "!! $img does NOT carry the b408 strings -- stale package."
        echo "   Check the kernel was actually recompiled: the object must be newer"
        echo "   than xnu/iokit/Kernel/arm/OP2GPU8916.cpp (b336 flashed as b335)."
        bad=1
    fi
    if ! grep -q "b408 CP_LOAD_STATE WORKS" "$dump"; then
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

if ! preflight out/b408-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b408 banner+verdicts all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b408, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b408-b1.img; then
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
