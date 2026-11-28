# b394: does the program reach the SP when it is emitted in the submission
# that draws?
#
# b393 answered its question and took its second branch. The fragment program
# became four IMMEDIATE moves of 1.0 into r0 plus `end` -- no constant, no
# memory, no varying, no fetch -- and the store did not move: 0 of 4,096
# target dwords were 0xffffffff, the value was 0x00ff0000 again, 32-byte
# period, row 40 equal to row 0. An instruction stream that reads nothing at
# all cannot produce that, so the shader is not authoring the value.
#
# But b393 also showed that "the program is not where the SP looks" is the
# wrong way to read it. The program was in the shader page at OBJ_START+984
# AND in HLSQ's state block 6 at offset 0 -- both places the SP can be told to
# fetch from -- and neither one changed anything.
#
# WHAT THIS STREAM HAS NEVER DONE is hand the SP that program in the
# submission that draws. Stage 2b uploads it, and then A306_D4_RESTORE_SET
# emits CP_INVALIDATE_STATE 0x7fff in front of the draw. fd3 does the
# opposite, and always has: fd3_emit_restore invalidates (fd3_emit.c:821),
# fd3_emit_state emits the program (:704), CP_DRAW_INDX follows (:930), all in
# one batch. fd3 also sets SPSHADERRESTART and SPCONSTFULLUPDATE in
# HLSQ_CONTROL_0 as part of that same emit, and the draw submission here has
# never written HLSQ_CONTROL_0 at all.
#
# So b394 moves the program emit -- as a unit, fd3's block in fd3's order --
# into the draw submission. The fragment program is b393's, unchanged.
#
# PRE-REGISTERED READINGS
#
#   uniform 0xffffffff, changed 4097, outside 0
#       THE PROGRAM REACHES THE SP. The FS runs, r0 is the fragment colour,
#       and every boot from b386 to b393 drew with a program the invalidate
#       had already discarded. 0x00ff0000 was then never a shader output.
#   still 0x00ff0000, changed 4097
#       delivered, after the invalidate, with the restart bits set, and still
#       not executed. Delivery and the invalidate are both excluded: the FS is
#       not dispatched, or SP_FS_OBJ_START+SHADEROBJOFFSET is not the fetch
#       address.
#   fences < 4/4, or the control dword missing
#       discard the boot. b344 returned 2/4 on this flag, but b344 ran before
#       CP_ME_INIT, so that 2/4 measured a pipe that never drained. This boot
#       re-measures it.
#
# ONE variable: where the program is emitted. Point size, point count, target,
# scan, control dword and MRT[0].REGID are b393's exactly.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b394}"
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

SHOW='b394 program emit INSIDE\|b394 row\|THE FS RUNS\|DELIVERED, STILL NOT EXECUTED\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b394-preflight.strings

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
    if ! grep -q "b394 program emit INSIDE" "$dump"; then
        echo "!! $img does NOT carry the b394 strings -- stale package."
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

if ! preflight out/b394-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b394 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b394, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b394-b1.img; then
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
