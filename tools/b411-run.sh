# b411: re-issue the constant block AFTER the restart, just before the draw
#
# b400-b408 established, in order: the FS completes a constant read (b400);
# the move commits and returns ZERO (b401); no base, offset or footprint
# changes that (b402/b404/b406/b407); no uploaded copy has ever been executed
# while all eight state fences land (b408). So the state is loaded and then
# discarded.
#
# b409: clearing SPSHADERRESTART (9) and SPCONSTFULLUPDATE (29) from the two
#       post-upload HLSQ writes WEDGED the draw -- fences 2/4, counter never
#       written, target untouched. The bits are required.
# b410: dropping only bit 29 -> draw ran (fences 4/4) and the store was still
#       0x00ffffff. So bit 29 is not the flush.
#
# By elimination the restart (bit 9) is what discards the state, and it cannot
# be removed because the draw needs it. The only order left is fd3 s:
# assert the restart, then upload, in the same submission, immediately before
# the draw. fd3_program_emit opens with HLSQ_CONTROL_0..3 and uploads after.
#
# The offset has to be fd3 s real one for that order, so DST_OFF goes to 0:
# fd3_emit_const writes DST_OFF(regid / 2) and ir3_const.h:47 asserts
# regid + sizedwords <= v->constlen * 4 -- constlen 4 vec4 = 16 dwords, so an
# absolute regid of 512 (this file s assumption since b398) fails the assert
# by construction. regid is stage-relative; the SP adds CONSTOBJECTOFFSET.
#
# b403 tried this and wedged the draw, but wrote its packet at a computed index
# 18 dwords before CP_DRAW_INDX. This one goes through the same writer helper
# the state submission uses, so it lands on a packet boundary.
#
# PRE-REGISTERED, byte 3 = r0.w = c0.x = 0.25 = 0x40
#
#   0x40ffffff  c0.x ARRIVED. The restart was the flush; the constant path is
#               closed and the same explanation covers the instruction buffer
#               b408 never executed.
#   0x00ffffff  the draw ran, the packet did not wedge it, and the FS still
#               reads zero: the restart is not the flush either, or the packet
#               needs a fence/WFI between it and CP_DRAW_INDX.
#   0xa5a5a5a5  the re-issue wedged the draw -- the same shape as b403.
#   other       a constant arrived but not c0.x; byte 3 names the entry.
#   uniform
#   not         the FS did not execute -- the register file.
#   uniform
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b411}"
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

SHOW='b411 the FS constant block\|b411 row\|b411 THE DRAW DID NOT\|b411 c0.x ARRIVED\|b411 STILL ZERO\|b411 A CONSTANT ARRIVED\|b411 NOT UNIFORM\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b411-preflight.strings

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
    if ! grep -q "b411 the FS constant block is RE-ISSUED" "$dump"; then
        echo "!! $img does NOT carry the b411 strings -- stale package."
        echo "   Check the kernel was actually recompiled: the object must be newer"
        echo "   than xnu/iokit/Kernel/arm/OP2GPU8916.cpp (b336 flashed as b335)."
        bad=1
    fi
    if ! grep -q "b411 c0.x ARRIVED" "$dump"; then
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

if ! preflight out/b411-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b411 banner+verdicts all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b411, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b411-b1.img; then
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
