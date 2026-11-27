#!/bin/bash
# b359: RB_MRT[0].BUF_BASE -- the one field in this driver that was chosen by
# reading which macro mesa uses rather than by measuring the hardware.
#
# Where the project stands after b358: the pipe executes the vertex stream
# (b357: 1 / 1,024 / 65,536 vertices cost 229 / 2,204 / 131,229 ticks on two
# boots that agreed to 2 ticks -- ~2.0 ticks per vertex, 570x for 570x the
# vertices), the draw retires (fences 4/4, me=0), and the target still reads
# `changed 0` on three clean boots out of four. ROP_CODE is now COPY (12) and
# that changed nothing, which is itself informative: the RB is not being told
# to write zero, it is writing nothing we can see.
#
# The field:
#
#   <bitfield name="COLOR_BUF_BASE" low="4" high="31" shr="5" type="hex"/>
#
# low=4 high=31 shr=5 is `reg = (addr >> 5) << 4` = addr/2. This driver writes
# the raw address, because fd3's sysmem path uses OUT_RELOC (fd3_gmem.c:118)
# instead of the packing macro its binning path uses (:114). If the field is
# packed, a raw write is decoded as (reg >> 4) << 5 = addr*2: four bytes per
# pixel written into memory nobody scans, no fault, no bus error, fences land.
# That is exactly what `changed 0` looks like.
#
# Three submissions, one point each, same state, one field different, and each
# run re-fills its 64 KiB window and scans it itself -- so run 0 and run 1 are
# two readings and not one shared silence:
#
#   run 0  BUF_BASE packed, (addr >> 5) << 4     the encoding test
#   run 1  BUF_BASE raw, addr                    the b340-b358 control
#   run 2  raw + the fd3-completeness bundle     window scissor (0x2079/7a),
#          RB_WINDOW_OFFSET (0x210e), DEPTH_REGID and SP_FS_MRT[1..3] = 0xFC
#          (INVALID_REG, not 0 = r0), and a 4092 px point
#
# Read it as:
#
#   run 0 changed > 0    the field is packed and every `changed 0` in this
#                        project is explained. Next boot: make run 0 the base.
#   run 1 changed > 0    the field is raw and b340 was right. The address is
#                        not the fault; run 2 bounds what is left.
#   only run 2 changes   the fault is in the bundle. One more boot splits it.
#   nothing changes      PA/SU primitive setup is the only block left unread.
#
# The page draw stays at step 1 (raw, 1.0 px, no bundle) as the cross-boot
# control: if the address is the fault it must keep saying `changed 0` while
# run 0 turns red.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b359}"
LIVE_SECS="${2:-30}"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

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

start_boot() {
    local img="$1" out="$2" secs="$3"
    rm -f "$out"
    if ! flash_boot "$img"; then
        echo "!! could not flash $img - NOT capturing (a stale ring would lie)"
        return 1
    fi
    fb fastboot reboot >/dev/null 2>&1
    python3 tools/m2-capture.py "$secs" "$out" >/dev/null 2>&1
    echo "    $out: $(wc -c < "$out" 2>/dev/null) bytes"
}

echo "=== boot 1 (cap 300), live capture ${LIVE_SECS}s ==="
start_boot out/vivo-xnu-b1.img "/tmp/${TAG}-live.log" "$LIVE_SECS" || exit 2

echo "    --- b359 runs and target scans, live ---"
grep -a "b359\|C3S: rewind\|C3D: 2b" \
    "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- b359 runs and target scans, from the ring ---"
grep -a "b359\|C3S: rewind\|C3D: 2b" \
    "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
