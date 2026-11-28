# b423: the VS constant block by SS_INDIRECT -- b420's fix, vertex stage.
#
# b422 put the vertex at the target corner (dw 0) while kVsConst is
# (0.5,0.5), which lands at dw 1007 or 3055. So the VS is not reading
# the block stateProbe() uploads, and that upload is SS_DIRECT -- the
# transport b420 proved does not deliver in the submission that draws.
#
# This boot adds ONE packet: kVsConst (same 16 dwords, NUM_UNIT 8,
# DST_OFF 0) into the same page at offset 64, loaded indirectly in the
# drawing submission. w goes 138 -> 141.
#
#   dw 1007/3055  MOVED to (0.5,0.5): the VS path is the FS path
#   dw 0          still at the corner: the VS has a fault the FS
#                 never had -- read w, DST_OFF, CONSTLEN
#   w != 141      the packet is not in the stream; nothing measured
#
# A 4092-px point paints the whole 64x64 target, so every readback this
# driver has taken is one uniform dword and the vertex position has
# never been visible. b410's counter shift hinted it was not fixed;
# nothing could see it. At 1.0 px the changed dwords ARE the position.
#
# Viewport translate 31.5, scale +/-32, dword = row*64 + col:
#   dw 1007  NDC (0.5,0.5)      YSCALE -32  -> the VS read kVsConst
#   dw 3055  NDC (0.5,0.5)      YSCALE +32  -> the VS read kVsConst
#   dw 2015  NDC (0,0)          either      -> the VS c0 read ZERO
#   dw 3968  NDC (-31/32,-31/32) YSCALE -32 -> a stale constant
#   dw    0  NDC (-31/32,-31/32) YSCALE +32 -> a stale constant
#   uniform  the point size did not take; no position readable
#
# b420 closed the transport: SS_INDIRECT delivers, uniform 0x40ffffff =
# c0.x = 0.25. But every constant read this driver has ever made is c0.x,
# because SWIZ and CONST in the #reg-const encoding have only ever held 0.
# A block that landed shifted by one dword would look identical.
#
# Two reads, two channels, one stored dword:
#   r0.z <- c0.z   SWIZ 2   low dword 0x00000002   reports byte 2
#   r0.w <- c1.x   CONST 1  low dword 0x00000004   reports byte 3
# kFsConst[2] = 0.75 (0xbf), kFsConst[4] = 0.5 (0x80) -- set this boot from
# 0, because a zero read cannot be told from an empty constant file.
#
#   0x80bfffff  both fields -- the block is addressable, transport general
#   0x00bfffff  c0.z only -- CONST (vec4 stride) wrong, SWIZ right
#   0x80ffffff  c1.x only -- CONST right, SWIZ wrong
#   0xff......  a lane kept its immediate 1.0: the const move did not run
#   0x00......  a lane read zero
#   w != 138    the program length moved; this boot measured something else
#
# Six boots varied everything around the load and one thing inside it was
# never touched: STATE_SRC. Every load this driver has emitted is SS_DIRECT,
# the CP writing the payload out of the ring. fd3_emit_const_bo
# (fd3_emit.c:59-81) is the same packet with SS_INDIRECT and an address in
# EXT_SRC_ADDR, so HLSQ fetches the data itself -- a different engine path.
# b420 changed only that: same 16 dwords, NUM_UNIT 8, DST_OFF 0, block 6,
# type 1, now in a page of their own. 3 dwords replace 19, so w=138 -- and
# that is unchanged this boot, which is the check that only the program moved.
#
#   w=138, 4/4, 0x40ffffff   the transport was the fault; constants close
#   w=138, 4/4, 0x00ffffff   the load retires and the data still does not
#                            land -> the fault is above the transport
#   w=138, <4/4              SS_INDIRECT is fatal here too; no packet can
#                            carry constants in the drawing submission
#   w=154                    the const page was never set up and the direct
#                            fallback ran -- this boot measured nothing new
#
# b400-b408, in order: the FS completes a constant read (b400); the move
# commits and returns ZERO (b401); no base, offset or footprint changes that
# (b402/b404/b406/b407); no uploaded copy has ever been executed while all
# eight state fences land (b408). The state is loaded and then discarded.
#
# b409: clearing SPSHADERRESTART (9) and SPCONSTFULLUPDATE (29) from the
#       post-upload HLSQ writes WEDGED the draw -- fences 2/4, counter never
#       written, target untouched. The bits are required.
# b410: dropping only bit 29 -> the draw ran (fences 4/4), store still
#       0x00ffffff. Bit 29 is not the flush.
# b414: one CP_NOP pair in front of the draw -> w=132, fences 4/4,
#       changed 4097. The stream HAS slack: length is not what lost
#       b367, b403 or b412. b415 changed that pair into the upload.
# b415: that pair became the FS constant upload -> w=149 (in the stream),
#       but fences 3/4 and sample counter 0/16: the draw never retired.
#       A CP_LOAD_STATE wedges where a CP_NOP at the same index does not,
#       so the LOAD left HLSQ unusable -- and the draw stream has never
#       written HLSQ_CONTROL_0; b416 added it, b419 gave it bit 29, and
#       neither rescued the load.
# b411: re-issued the block in drawPoint() before CP_DRAW_INDX -> STILL ZERO,
#       and the stream was still 130 dwords, so the packet never entered it.
#
# b411 measured nothing because of a configuration fact that was never
# checked: op2_gpu=6143 has OP2_GPU_FLAG_POINT (bit 11) CLEAR. Stage 2d does
# not run at all in this configuration -- the log contains no C3P line -- and
# the live draw is 2e, the wide draw. Reading a function and assuming it runs
# is the trap this project already records for op2_c3_shader_bind(); it caught
# b411.
#
# Where that leaves the order:
#
#   stateProbe()   HLSQ_CONTROL_0 with the bits, then 4x CP_LOAD_STATE
#   drawState()    HLSQ_CONTROL_0 with SPSHADERRESTART   <-- the flush
#   drawSysmem()   the wide draw, no HLSQ_CONTROL_0 write at all
#
# The only position that is both after the restart and in a stream that runs
# is inside drawState(), after its HLSQ_CONTROL_0 write. b403 tried the other
# end -- inside the wide draw's own stream -- and wedged it (fences 3/4).
# This boot appends the block just before the G4 fence of drawState, so the
# G4 fence itself proves the CP walked the packet.
#
# PRE-REGISTERED, byte 3 = r0.w = c0.x = 0.25 = 0x40
#
#   0x40ffffff  c0.x ARRIVED. SPSHADERRESTART was the flush, and the constant
#               path is closed. The same explanation covers the instruction
#               buffer b408 never executed.
#   0x00ffffff  the draw ran, G4 landed, and the FS still reads zero: the
#               restart is not the flush either and constant RAM never
#               receives anything from CP_LOAD_STATE on this part.
#   G4 missing  the packet stopped 2c -- drawState reports groups 3/4.
#   other       a constant arrived but not c0.x; byte 3 names the entry.
#   uniform
#   not         the FS did not execute -- the register file.
#   uniform
#
set -uo pipefail
cd "$(dirname "$0")/.."
# b416: added fd3's HLSQ_CONTROL_0 in front of the flush -> w=154, still
#       fences 3/4 and counter 0/16. The order is not the fault.

TAG="${1:-b423}"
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

SHOW='b423 THE VS CONSTANT\|b423 row\|b423 THE DRAW DID NOT\|b423 SPATIAL\|b423 STILL UNIFORM\|C3D: groups\|C3D: stopped\|wide draw: fences\|WIDE draw into\|WIDE CONTROL MISSING\|THE RB WROTE\|nothing was written\|SAMPLE counters\|SAMPLE raw\|FRAGMENTS REACHED\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b423-preflight.strings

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
    if ! grep -q "b423 THE VS CONSTANT BLOCK BY SS_INDIRECT" "$dump"; then
        echo "!! $img does NOT carry the b423 strings -- stale package."
        echo "   Check the kernel was actually recompiled: the object must be newer"
        echo "   than xnu/iokit/Kernel/arm/OP2GPU8916.cpp (b336 flashed as b335)."
        bad=1
    fi
    if ! grep -q "b423 SPATIAL" "$dump"; then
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

if ! preflight out/b423-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b423 banner+verdicts all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b423, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b423-b1.img; then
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
