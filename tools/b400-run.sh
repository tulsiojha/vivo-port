# b400: the marker program -- does the FS abort on a constant read, or read
# nothing?
#
# b397 (mov r0, c0 on the FS own page), b398 (DST_OFF 64) and b399 (DST_OFF 256)
# all stored the register-file pattern while b396s four immediate moves on the
# same page stored 0xffffffff over all 4,096 dwords. Upload placement is
# therefore excluded as a class, and the question left is whether the FS
# COMPLETES a constant-source instruction at all.
#
# A constant is uniform by definition, so an FS that read the wrong vec4 would
# still store ONE value. The observed per-thread alternation means r0 was never
# written. So the marker program puts the constant read FIRST and three known
# immediates after it:
#
#   mov r0.x, c0.x     <-- instruction 0, the read under test
#   mov r0.y, 1.0      <-- the b396 control
#   mov r0.z, 1.0
#   mov r0.w, 1.0
#   end
#
# Same five instructions, same page, same MRT[0].REGID 0, same DST_OFF 256. The
# instruction stream is the only variable.
#
# PRE-REGISTERED READINGS
#
#   uniform 0xffffffff
#       the FS reached end and every immediate landed, but the constant move
#       wrote nothing. Launch and store are sound; the fault is the READ.
#       Next: CONSTFOOTPRINT (we write constlen-1 = 3, fd3 writes constlen+1),
#       the constant base, CONSTLENGTH.
#   uniform 0xffffff40 or 0x40ffffff
#       c0.x = 0.25 arrived. The byte index names the channel order, which no
#       boot has ever measured, and nothing in the constant path is broken.
#   uniform 0xffffff00 or 0x00ffffff
#       the move executed and read ZERO: the upload is not where the FS reads
#       it. CONSTOBJECTOFFSET.
#   not uniform
#       the FS aborted on the constant read and never reached the immediates.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b400}"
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

SHOW='b400 FS program\|b400 row\|b400 FS ABORTED\|b400 FS COMPLETED\|b400 CONSTANT ARRIVED\|b400 CONSTANT READ ZERO\|b400 UNIFORM BUT\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b400-preflight.strings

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
    if ! grep -q "b400 FS program" "$dump"; then
        echo "!! $img does NOT carry the b400 strings -- stale package."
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

if ! preflight out/b400-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b400 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b400, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b400-b1.img; then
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
