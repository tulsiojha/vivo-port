# b409: the uploads were always landing -- the flush came AFTER them
#
# b400: the FS completes a constant-source instruction.
# b401: the move commits and returns ZERO (byte 3 0xff -> 0x00).
# b402: base 0, but the base never reached the draw.
# b403: re-uploading next to the draw wedged the draw.
# b404: CONSTFOOTPRINT 3 -> 5, still 0x00ffffff.
# b405: CACHE mode with differing copies -> the page program. Retired.
# b406: DST_OFF 0 with base 128 -> 0x00ffffff, same as 256.
# b407: base 0, both registers agreeing -> 0x00ffffff. Constant RAM is empty
#       at entry 0 too, i.e. from BOTH stages, not just the FS window.
# b408: BUFFER mode with a DIFFERENT program in block 6 -> 0x00ffffff, the
#       page program. No uploaded copy has ever been executed.
#
# b408 also showed all EIGHT state fences landing, so the CP walks the
# uploads. The state is loaded and then lost, and the loss is in the order:
#
#   stateProbe()   HLSQ_CONTROL_0 WITH SPSHADERRESTART (9) and
#                  SPCONSTFULLUPDATE (29), then 4x CP_LOAD_STATE
#   drawState()    HLSQ_CONTROL_0 with both bits   <-- flush after the upload
#   drawPoint()    HLSQ_CONTROL_0 with both bits   <-- flush after the upload
#   CP_DRAW_INDX
#
# fd3 does it the other way round: fd3_program_emit opens with
# HLSQ_CONTROL_0..3 (fd3_program.c:228) and the uploads follow in the same
# batch. The two bits are not configuration -- per fd3_program.c:230-234 they
# flush the SP s caches and are only needed when a program or constant block
# has JUST been written.
#
# One variable: drawState() and drawPoint() now write HLSQ_CONTROL_0 without
# those two bits (A306_HLSQ0_STEADY). stateProbe() keeps them, because there
# the uploads follow, which is fd3 s order. Block 6 is back to the page s own
# program so the boot measures constants and nothing else.
#
# PRE-REGISTERED, byte 3 = r0.w = c0.x = 0.25 = 0x40
#
#   0x40ffffff  c0.x ARRIVED. The upload always landed; the flush after it was
#               the fault. The constant path is closed, and the same
#               explanation covers the instruction buffer that never ran.
#   0x00ffffff  still zero. The flush is not the fault -- and the draw still
#               ran, so the bits do not start the SP either. Next: re-assert
#               them in drawPoint() only, which is the last write before
#               CP_DRAW_INDX.
#   other       a constant arrived but not c0.x: the flush was the fault and
#   uniform     only the entry is wrong; byte 3 names it.
#   not         the FS did not execute. If the sample counter also read zero,
#   uniform     the restart bits kick the SP and must move BEFORE the uploads
#               rather than be removed.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b409}"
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

SHOW='b409 SPSHADERRESTART\|b409 row\|b409 c0.x ARRIVED\|b409 STILL ZERO\|b409 A CONSTANT ARRIVED\|b409 NOT UNIFORM\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b409-preflight.strings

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
    if ! grep -q "b409 SPSHADERRESTART" "$dump"; then
        echo "!! $img does NOT carry the b409 strings -- stale package."
        echo "   Check the kernel was actually recompiled: the object must be newer"
        echo "   than xnu/iokit/Kernel/arm/OP2GPU8916.cpp (b336 flashed as b335)."
        bad=1
    fi
    if ! grep -q "b409 c0.x ARRIVED" "$dump"; then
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

if ! preflight out/b409-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b409 banner+verdicts all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b409, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b409-b1.img; then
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
