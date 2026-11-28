#!/bin/bash
# b393: does the fragment shader execute the program in the shader page at all?
#
# b392 answered its question and took its second branch. Pointing
# SP_FS_MRT[0].REGID at r1 -- a register nothing writes -- changed the store:
# `changed 4097`, `outside 0`, and the target went from two fixed patterns to a
# per-pixel spread (0000ff00, 000000ff, 0000ffff, 00000094, 0000ffa2, 00000007),
# period 32 dwords, row 40 different from row 0.
#
# So the RB DOES read SP_FS_MRT[0], the register it names IS the fragment
# colour, and r0 is not c0. The store path is now excluded by measurement for
# the fifth boot running: coverage, address, BUF_BASE packing, pitch, tile mode,
# format, swap.
#
# TWO READINGS SURVIVE, and no change to a constant can separate them:
#
#   (a) the FS executes `mov r0, c0` and c0 does not arrive;
#   (b) the FS does not execute the program at fShaderPhys+984, so r0 and r1
#       are stale register-file content -- which is exactly the shape b392
#       measured: a stable per-pixel r0, a per-pixel varying r1, and neither
#       moving when c0 moved (b387).
#
# Every field of the constant path was checked offline against fd3 before
# spending this boot, and every one is a match: block 6 / type 1, DST_OFF 0
# (stage-relative -- ir3_const.h asserts regid + sizedwords <= constlen*4),
# NUM_UNIT 8 over 16 dwords, CONSTSTARTOFFSET 128 vec4, CONSTOBJECTOFFSET 128
# vec4, SHADEROBJOFFSET 123, INSTRBUFFERMODE BUFFER (bit 1 = 1), FULLREGFOOTPRINT
# 1, SPCONSTFULLUPDATE set, CONSTMODE 0. The constant upload is not a suspect
# any more; it is a field-by-field match.
#
# So this boot stops asking about constants. The fragment program becomes four
# IMMEDIATE moves of 1.0 into r0 plus `end` -- the same ten dwords, no constant,
# no memory, no varying, no fetch. The value of r0 now depends on the
# instruction stream and nothing else.
#
# PRE-REGISTERED READINGS
#
#   all 4,096 target dwords 0xffffffff, changed 4097, outside 0
#       THE FS RUNS. r0 is its output, the store is sound, and the fault is the
#       constant file after all -- but now a small question: the FS does not
#       read c0 from where it is written. Next: move the upload, or move the
#       FS's CONSTSTARTOFFSET, and see which one moves the value.
#   anything else, 0x00ff0000 in particular
#       THE FS DOES NOT RUN THIS PROGRAM. The value does not come from the
#       instruction stream, so r0/r1 are stale register-file content and the
#       fault is program launch -- SHADEROBJOFFSET, OBJ_START, LENGTH, or the
#       FS never being dispatched. That is upstream of every constant and every
#       RB field this project has tested, and it makes b386-b392's whole
#       constant thread moot rather than wrong.
#   fences < 4/4, or the control dword missing
#       discard: the submission did not retire, or the scan is not looking at
#       the memory the GPU was pointed at.
#
# ONE variable: the fragment program. MRT[0].REGID returns to 0 because b392
# answered it, and point size, point count, target, scan and control dword are
# b392's exactly.
#
# 0xffffffff is chosen so the prediction cannot be reached by any channel order,
# swap, clamp or the 0xa5a5a5a5 prefill: RGBA8 of (1,1,1,1) is all ones under
# every one of them.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b393}"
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

SHOW='b393 FS = 4x\|b393 row\|THE FS RUNS\|THE FS DOES NOT RUN\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b393-preflight.strings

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
    if ! grep -q "b393 FS = 4x" "$dump"; then
        echo "!! $img does NOT carry the b393 strings -- stale package."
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

if ! preflight out/b393-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b393 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b393, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b393-b1.img; then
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
