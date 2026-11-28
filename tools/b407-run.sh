# b407: is the FS constant READ dead, or is the UPLOAD not landing?
#
# b400: the FS completes a constant-source instruction.
# b401: the move commits and returns ZERO (byte 3 0xff -> 0x00).
# b402: base 0 gave the same store, but the base never reached the draw
#       (drawState rewrote HLSQ_FS_CONTROL with a hardcoded 128).
# b403: re-uploading the const block next to the draw wedged the draw.
# b404: CONSTFOOTPRINT 3 -> 5, fences 4/4, still 0x00ffffff.
# b405: CACHE mode with a different program in block 6 -> still the page
#       program. Retired: fd3_program.c:486 shows BUFFER is the mode that
#       uploads and executes the instruction buffer, CACHE fetches from
#       OBJ_START -- the reverse of what b405 assumed.
# b406: DST_OFF 0 with base 128 (the consistent pair under the stage-relative
#       reading) -> 0x00ffffff, byte for byte b404 with 256 (the consistent
#       pair under the absolute reading).
#
# Both readings of DST_OFF have now failed in the one configuration each makes
# consistent, so a base/offset mismatch is excluded under either
# interpretation. Two explanations remain:
#
#   (A) the FS constant read returns zero wherever it points
#   (B) the FS constant upload never lands
#
# This boot separates them. The base goes to 0 -- consistently, in
# SP_FS_OBJ_OFFSET and in HLSQ_FS_CONTROL, which b402 did not -- so the FS
# reads the VS s c0 = (0.5, 0.5, 0.0, 1.0) at entry 0: data this driver wrote,
# at the entry the VS itself reads. DST_OFF returns to 256 so the FS s own
# upload cannot overwrite the entry under test.
#
# PRE-REGISTERED, byte 3 = r0.w = c0.x = 0.5 = 0x80 or 0x7f
#
#   0x80/0x7f   (A) is false. The read works and serves entry 0, so the FS s
#               own window at 128 has never been filled -- (B). The fault is
#               the FS constant upload, not the read.
#   0x00        (A). The read is dead, and every placement and base measured
#               since b397 is void as evidence about delivery.
#   0x40        neither: the FS upload landed at entry 0 with base 0 and the
#               read works. The path is closed and only the window address
#               is wrong.
#   not         the stale register-file shape: the FS did not execute.
#   uniform
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b407}"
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

SHOW='b407 FS constant base\|b407 row\|b407 THE FS READS ENTRY\|b407 c0.x ARRIVED FROM\|b407 THE READ IS DEAD\|b407 THE READ IS A\|b407 A CONSTANT ARRIVED\|b407 NOT UNIFORM\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b407-preflight.strings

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
    if ! grep -q "b407 FS constant base" "$dump"; then
        echo "!! $img does NOT carry the b407 strings -- stale package."
        echo "   Check the kernel was actually recompiled: the object must be newer"
        echo "   than xnu/iokit/Kernel/arm/OP2GPU8916.cpp (b336 flashed as b335)."
        bad=1
    fi
    if ! grep -q "b407 THE FS READS ENTRY" "$dump"; then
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

if ! preflight out/b407-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b407 banner+verdicts all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b407, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b407-b1.img; then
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
