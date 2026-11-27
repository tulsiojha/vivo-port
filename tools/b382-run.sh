#!/bin/bash
# b382: is RB_MRT[0].BUF_BASE packed as (addr>>5)<<4?
#
# b380 proved fragments reach the RB (its own sample counter moved). b379
# excluded the SMMU. b377 proved the target window is live with a CP_MEM_WRITE
# through the same tgtPhys. b381 proved GMEM_BYPASS tracks. So the store is
# being made and is landing somewhere nobody looked.
#
# a3xx.xml: COLOR_BUF_BASE is `low=4 high=31 shr=5`, i.e. the register takes
# (addr>>5)<<4. This driver has written the raw address since b340. The
# hardware reconstructs address = field<<5, so a raw write puts the store at
#
#     (addr & ~0xf) << 1        -- 2x the intended address, not 32x
#
# which for an allocation in RAM lands outside the buffer, usually outside RAM,
# where a bypassed SMMU drops it silently. No fault, VBIF busy, `changed 0`.
#
# Why raw looked right: fd3 reaches this register via OUT_RELOCW(shift=-1)
# (fd3_gmem.c:120), not the packing macro. -1 is freedreno's "use the
# register's own shr/low". The only two registers in all of fd3 that get -1 are
# exactly the two the XML declares shr=5 -- this one and RB_COPY_DEST_BASE.
# SP_VS_PVT_MEM_ADDR gets an explicit 0 and works only because its field is
# low=5 shr=5, where raw and packed are the same number. This field is low=4
# shr=5, where they are not.
#
# b359 tested packed and got silence, and that has been load-bearing ever
# since. It should not be: b359 ran both encodings as two rungs in one boot,
# the confound this project has paid for at b328, b337-b339 and b367. b382
# asks it as ONE submission, with b380's draw unchanged and the sample counter
# still armed so "fragments reached the RB" is re-proved in the same boot.
#
#   hit at the base, 4092 px worth of change   BUF_BASE was the bug; the
#                                              store works and every
#                                              `changed 0` since b319 was
#                                              this one field
#   control lands, nothing else                packed is wrong too, measured
#                                              properly for the first time;
#                                              the RB then writes to neither
#                                              address and the question moves
#                                              to GMEM/resolve for real
#   control missing                            the scan proves nothing; no
#                                              conclusion either way
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b382}"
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
    echo "    (device left as-is; b382 keeps the wedge guard, so a failed"
    echo "     submission returns instead of cascading into a second one)"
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

SHOW='b382 BUF_BASE PACKED\|wide draw: submitting\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|SAMPLE raw2\|sample counter\|FRAGMENTS REACHED\|probing RB_MODE_CONTROL\|GMEM_BYPASS readback\|GMEM_BYPASS EXISTS\|GMEM_BYPASS DOES NOT\|SMMU logged no fault\|4/4 -- the draw\|WEDGED at step\|nothing after step\|Waiting on <dict'

echo "=== boot 1: flash b382, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b382-b1.img; then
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
