# b396: does the FS execute from its own OBJ_START?
#
# b396 was discarded on its second branch, and it was the last cheap ordering
# hypothesis: omitting CP_INVALIDATE_STATE from the draw submission changed
# nothing (fences 4/4, changed 4097, 0x00ff0000, 0 of 4,096 dwords 0xffffffff).
# b394 had already closed the other side by wedging HLSQ when the program was
# moved into the draw submission.
#
# So four classes are excluded by measurement: the store and its addressing
# (b386-b391), the constant file (b387, b393 -- the program is immediates), the
# instruction stream itself (b393), delivery and the invalidate (b394, b396).
# Every FS register offset and field has been re-checked against a3xx.xml.
#
# WHAT IS LEFT IS THAT THE FS READS SOMETHING THAT IS NOT THIS PROGRAM. Both
# stages have shared one page: the VS at offset 0, the FS at (128 - 5) * 8 =
# 984 with SHADEROBJOFFSET 123 (fd3 fsoff). That arithmetic has never been
# tested. If SHADEROBJOFFSET is not in 8-byte units, or is not added to
# OBJ_START, the FS has been fetching something else since b343 -- and every
# boot from b343 to b396 looks exactly as it does.
#
# b396 allocates a page of its own for the FS, puts the program at offset 0 of
# it, points SP_FS_OBJ_START_REG at that page and sets SHADEROBJOFFSET 0. One
# variable: the FS program address. The VS keeps the shared page, the state
# memory upload (block 6, offset 0) is unchanged, the program is still four
# immediate moves of 1.0 and end, and the submission is b396s.
#
# PRE-REGISTERED READINGS
#
#   uniform 0xffffffff, changed 4097, outside 0
#       THE FS EXECUTES from its own OBJ_START. 123 was never the address, or
#       not in 8-byte units, and the fault was ours from b343.
#   still 0x00ff0000, changed 4097
#       THE FS IS NOT DISPATCHED. Where the program lives cannot matter any
#       more, so the fragment stage is never entered -- upstream of every SP
#       and RB field this project has tested.
#   fences < 4/4, or the control dword missing
#       discard: the submission did not retire.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b396}"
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

SHOW='b396 FS has its OWN page\|b396 row\|THE FS RUNS\|THE FS IS NOT DISPATCHED\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|sample counter\|FRAGMENTS REACHED\|the sample counter ran and read ZERO\|ZPASS_DONE did not write\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

preflight() {
    local img="$1" bad=0 dump=/tmp/b396-preflight.strings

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
    if ! grep -q "b396 FS has its OWN page" "$dump"; then
        echo "!! $img does NOT carry the b396 strings -- stale package."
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

if ! preflight out/b396-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b396 strings all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b396, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b396-b1.img; then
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
