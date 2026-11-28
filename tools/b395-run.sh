# b395: is CP_INVALIDATE_STATE discarding the shader program?
#
# b394 was discarded on its own pre-registered third branch. Putting fd3's
# program-emit block into the drawing submission returned `fences 2/4`,
# `changed 1` (the control dword only) and `pipe_busy_or=0x00000` with
# `front19_29=0x400` -- HLSQ the only block set, no pipe block ever asserting.
# So the bind block wedges HLSQ by itself, and the program cannot be moved
# forward into the draw submission as emitted.
#
# b394 also retires the reason that flag was re-tested at all: b344's 2/4 was
# NOT the missing CP_ME_INIT. b394 reproduced the identical 2/4 with ME_INIT
# present and the witness names HLSQ as the place.
#
# SO THE HYPOTHESIS MOVES TO THE OTHER SIDE OF THE SAME ORDERING. fd3
# invalidates state at the top of every batch (fd3_emit.c:821) and then
# re-emits the program in that same batch (:704) before drawing (:930). This
# driver uploads the program in stage 2b -- a different submission -- and then
# emits CP_INVALIDATE_STATE 0x7fff in front of the draw. The SP is therefore
# invalidated AFTER the only program it was ever given, on every boot from
# b386 to b393.
#
# b345 added that packet as part of fd3's restore set and called it neutral,
# but "neutral" then meant "no pixel appeared" -- which is exactly what a
# discarded program looks like. It has never been measured on its own.
#
# b395 omits the packet and nothing else. The rest of the restore set, the
# state groups, the target, the scan, the control dword and the fragment
# program (four immediate moves of 1.0 into r0 + end) are b393's exactly.
#
# PRE-REGISTERED READINGS
#
#   uniform 0xffffffff, changed 4097, outside 0
#       THE INVALIDATE WAS DISCARDING THE PROGRAM. The FS executes what 2b
#       uploads, r0 is the fragment colour, and 0x00ff0000 was never a shader
#       output. Then the fix is ordering, and the constant thread reopens with
#       a program that actually runs.
#   still 0x00ff0000, changed 4097
#       not the invalidate. The program is present and still not executed, so
#       the fault is dispatch -- the FS is never entered, or
#       OBJ_START+SHADEROBJOFFSET is not the fetch address.
#   fences < 4/4, or the control dword missing
#       discard: the submission did not retire, or the scan is looking at the
#       wrong memory.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b395}"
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

SHOW='b395 CP_INVALIDATE_STATE OMITTED\|b395 row\|THE FS RUNS\|NOT THE INVALIDATE\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b395-preflight.strings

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
    if ! grep -q "b395 CP_INVALIDATE_STATE OMITTED" "$dump"; then
        echo "!! $img does NOT carry the b395 strings -- stale package."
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

if ! preflight out/b395-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b395 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b395, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b395-b1.img; then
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
