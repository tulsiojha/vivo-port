#!/bin/bash
#
# b611 -- EXPORT r0: the register the vertex program actually WRITES.
#
# WHERE THE LAST THREE BOOTS LEFT IT
#
#   b605, b608, b609, b610 all wedge on the first draw that carries the
#   varying wiring, and all four are identical: `landed 4` x1, `landed 0` x11,
#   `fences 0/4` x30, `fences 3/4` x2, rptr frozen at 8400, fault 0x00000000
#   int0 0x00000000, busy VPC,SP,HLSQ.
#
#   The control that makes this the WIRING and not the geometry is b604, which
#   has no wiring at all: 7 reps, **14 draws landed, 0 empty, 0 x `fences 0/4`,
#   rptr never frozen** -- and those reps are the same two heights, 512 and
#   256. So the height is not a variable and the wiring is causal.
#
#   Two fields have now been varied with NO effect:
#     b609  SP_VS_OUT[0].A_REGID 8 -> 4   (r2 -> r1)
#     b610  STRIDE_IN_VPC       1 -> 2   (the value the blob never writes)
#   Both wedged byte-for-byte. That invariance is the evidence: whatever wedges
#   is wrong for every register and every stride.
#
# WHAT r1 AND r2 HAVE IN COMMON
#
#   NO INSTRUCTION WRITES THEM. `kIr3FetchVertex` is
#
#       mov.f32f32 r0.x, r1.x     r1 is the SOURCE
#       mov.f32f32 r0.y, r1.y
#       mov.f32f32 r0.z, c0.z
#       mov.f32f32 r0.w, c0.w
#
#   r1 is the fetched attribute and r2 is written by nothing at all. r0 is the
#   only register an instruction in this driver produces. If the VPC will only
#   assemble a varying from a register the shader WROTE, then r1 and r2 both
#   stall it and r0 does not -- which predicts all four boots and this one.
#
# WHAT b611 CHANGES -- ONE FIELD: A_REGID 4 -> 0
#
#   0x604 -> 0x600. Same A_COMPMASK 3, same A_HALF 0, same TOTALVSOUTVAR 1,
#   same VPC_DST 8, same PRIMVTX 0x242, same named FS, no scale.
#
#   Why r0 and not "delete the declaration": deleting SP_VS_OUT[0] tests the
#   same idea negatively but leaves TOTALVSOUTVAR 1 describing a varying that
#   is not declared -- two faults at once. Exporting r0 keeps the declaration
#   internally consistent.
#
#   The varying this produces is the CLIP POSITION, not a UV. That is
#   deliberate. The question is whether the pipe moves at all; a boot that
#   retires proves the mechanism and says nothing about the value.
#
# THE IDENTIFICATION PROBLEM
#
#   b611 is STRING-IDENTICAL to b610, b609, b608 and b605. **The sha256 is the
#   whole identity**; the capture's LINK line is the second check and must read
#   VS_OUT0 0x00000600 and PRIMVTX 0x242.
#     b611 = 1ba9793b587edeb636eeee93074ea2567703b95a7217de4d1e24a27f28f6a5d0
#     b610 = f9d7b3836f4d51d6c136bf1678e9b7877e30b921d16314eb029281f407bde9c6
#     b609 = bf658d041e25eeb4b199c9df3f43b8b07889b6f8dcc4a480cbd9f06ad2f9ad66
#     b608 = 304ae4ffbd1904caba2a6cb4f6539f7dbcd3a2e292913e4ffb308ead5d21f014
#     b605 = 5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071
#   Every one of the five wedges. Flashing the wrong one looks like a b611
#   result, so all four are refused by hash.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b611 BOOTS and the band's draws retire
#     -> the VPC requires a register an INSTRUCTION wrote. r1 and r2 were never
#        candidates. The fix is a sixth vertex instruction exporting a register
#        it writes -- and the length invariant must be RE-DERIVED, not assumed
#        broken: A306_INSTRLEN feeds SP_VS_LENGTH_REG and every program in this
#        driver is 5 instructions.
#     -> the value is the clip position, so the band will paint something flat
#        and wrong. That is expected and is NOT a failure of this boot.
#
#   b611 WEDGES identically
#     -> even an instruction-written register stalls the VPC, so the export is
#        not the wedge and the four words are innocent. What is left is that
#        these registers cannot be written PER DRAW at all: the base state
#        already writes SP_VS_PARAM_REG as part of a 3-dword block from 0x22c4
#        (:7427), and this per-draw write is the only thing in the file that
#        touches the VS output declaration mid-ring.
#
#   b611 PANICS -> a new fault, recorded as one.
#
# HOW TO READ IT WITHOUT TRUSTING A VERDICT
#
#   `landed`, the control's `fences` count, and whether rptr moves. NOT
#   `changed` -- the FS is the named program and the varying is the position,
#   so a flat wrong colour is the expected reading and verdict (K) must not be
#   run on this capture.
#
TAG="${1:-b611}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b611-b1.img"

FB="./tools/platform-tools/fastboot"
[[ -x "$FB" ]] || FB="/opt/homebrew/bin/fastboot"
[[ -x "$FB" ]] || FB="fastboot"

fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i out
    for i in $(seq 1 "${1:-400}"); do
        if out=$(fb "$FB" devices 2>/dev/null); then
            case "$out" in
            *fastboot*) return 0 ;;
            esac
        fi
        sleep 1
    done
    return 1
}

recover() {
    echo
    echo "!! INTERRUPTED -- flashing the known-good image"
    if [[ -f "$RECOVERY" ]]; then
        fb "$FB" flash boot "$RECOVERY" >/dev/null 2>&1
        fb "$FB" reboot >/dev/null 2>&1
        echo "   recovery flashed and rebooted"
    else
        echo "   !! $RECOVERY missing -- the phone is on the experiment image"
    fi
    exit 130
}
trap recover INT TERM

preflight() {
    local img="$1" bad=0 dump=/tmp/b611-preflight.strings
    local want_sha="1ba9793b587edeb636eeee93074ea2567703b95a7217de4d1e24a27f28f6a5d0"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b611)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        f9d7b383*) echo "   that is b610 -- it WEDGES and is string-identical" \
                        "to b611. Refusing." ;;
        bf658d04*) echo "   that is b609 -- it WEDGES and is string-identical" \
                        "to b611. Refusing." ;;
        304ae4ff*) echo "   that is b608 -- it WEDGES and is string-identical" \
                        "to b611. Refusing." ;;
        5254d514*) echo "   that is b605 -- it WEDGES and is string-identical" \
                        "to b611. Refusing." ;;
        ab7592c6*|3d916b6f*|15cbf2c4*) echo "   that build PANICS. Refusing." ;;
        esac
        return 1
    fi

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then echo "!! no metal=2"; bad=1; fi
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! no cpus=2 -- the phone will boot-loop at ~6 s"; bad=1; fi
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! op2fb_bands=1 would paint over the band"; bad=1; fi
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ "$gpuarg" != "2047" ]]; then
        echo "!! op2_gpu=${gpuarg:-none}, want 2047"; bad=1; fi
    if ! grep -qF "op2gt=1" "$dump"; then
        echo "!! no op2gt=1 -- this image would boot with no band. Refusing."
        bad=1; fi

    local t
    for t in "b603 VAR %ux%u -- the FS reads the varying" "b603 LINK VS_OUT0"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing \"$t\" -- the WIRING is not in this build"; bad=1; fi
    done
    if grep -qF "b603 SCALE c0x" "$dump"; then
        echo "!! carries \"b603 SCALE c0x\" -- the scale is in, and the scale"
        echo "   is separately fatal (b603/b606/b607 all panicked with it)."
        bad=1
    fi
    for t in "b592 rep %u of %u at vsync %u tick %llu" \
             "b590 sentinel 0x%08x into rows 0..%u of %u columns" \
             "b588 DRAW LOCK %s -- one draw at a time"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\""; bad=1; fi
    done

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b611's; VAR+LINK IN, SCALE OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "               NOTE: b611 is string-identical to b610/b609/b608/b605."
    echo "               The hash is the whole identity, and the capture's"
    echo "               own VS_OUT0 value is the second check."
    return 0
}

echo "=== b611: A_REGID 4 -> 0, the varying exported from r0, which the VS writes ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b611.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b611.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b611.log
fi
fb "$FB" reboot >/dev/null 2>&1
L="/tmp/${TAG}-live.log"
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L")
P=$(grep -ac 'OP2 PANIC' "$L")
A=$(grep -ac 'b584 C arm 3' "$L")
V=$(grep -ac 'b603 VAR' "$L")
L2=$(grep -ac 'b603 LINK' "$L")
LAND4=$(grep -ac 'b587 M3 surface.*landed 4' "$L")
LAND0=$(grep -ac 'b587 M3 surface.*landed 0' "$L")
F04=$(grep -ac 'fences 0/4' "$L")
F34=$(grep -ac 'control: fences 3/4' "$L")
FROZEN=$(grep -a 'control: fences' "$L" | grep -ac 'rptr 8400')
# THE SECOND IDENTITY CHECK: the capture prints both fields it wrote.
VSOUT=$(grep -a 'b603 LINK VS_OUT0' "$L" | head -1 |
        sed 's/.*VS_OUT0 0x\([0-9a-f]*\).*/\1/')
PVTX=$(grep -a 'b603 LINK VS_OUT0' "$L" | head -1 |
        sed 's/.*PRIMVTX 0x\([0-9a-f]*\).*/\1/')
echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    'b584 C arm 3'       : $A"
echo "    b603 VAR / LINK      : $V / $L2"
echo "    VS_OUT0 as written   : ${VSOUT:-<absent>}   (b611 must print 00000600)"
echo "    PRIMVTX as written   : ${PVTX:-<absent>}      (b611 must print 242)"
echo "    band draws landed 4  : $LAND4   (a draw that retired)"
echo "    band draws landed 0  : $LAND0   (drawSurface returned true, empty)"
echo "    control fences 0/4   : $F04"
echo "    control fences 3/4   : $F34   (the wedge's own signature)"
echo "    'rptr 8400' (frozen) : $FROZEN"
echo
echo "=== the ring: does the read pointer move? ==="
grep -a 'control: fences' "$L" | sed 's/.*rbbm \([^ ]*\) busy.*rptr \([0-9]*\) wptr \([0-9]*\)/rbbm \1 rptr \2 wptr \3/' | tail -6 | sed 's/^/      /'
echo
echo "=== reading it ==="
if [[ -n "$PVTX" && "$PVTX" != "242" ]]; then
    echo "    THE IMAGE WAS NOT b611. PRIMVTX read 0x$PVTX, not 0x242, so the"
    echo "    field under test did not move. Nothing below is a b611 result."
elif [[ -n "$VSOUT" && "$VSOUT" != "00000600" ]]; then
    echo "    THE IMAGE WAS NOT b611. VS_OUT0 read 0x$VSOUT, not 0x00000600."
elif (( P > 0 )); then
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build. The scale is absent here, so this is not b603."
elif (( LAND4 >= 2 )) && (( F04 == 0 )) && (( FROZEN == 0 )); then
    echo "    DREW -- the band's draws retired and the ring advanced."
    echo "    -> THE VPC REQUIRES A REGISTER AN INSTRUCTION WROTE. r1 and r2"
    echo "       were never candidates: nothing writes them. r0 is, and r0"
    echo "       works. That is the mechanism, and it explains all four"
    echo "       wedging boots without any of them being a mis-encoded field."
    echo "    -> the value is the CLIP POSITION, so the band paints something"
    echo "       flat and wrong. Expected; not a failure of this boot."
    echo "    -> the fix is a SIXTH vertex instruction exporting a register it"
    echo "       writes. Do not assume the length invariant breaks: A306_INSTRLEN"
    echo "       feeds SP_VS_LENGTH_REG, so re-derive what changes before"
    echo "       spending it. Then the scale, which is still unsolved."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    STILL WEDGED -- fences 3/4 and/or rptr frozen, exactly as b610."
    echo "    -> even an instruction-written register stalls the VPC, so the"
    echo "       EXPORT is not the wedge and the four words are innocent."
    echo "    -> what is left: these registers cannot be written PER DRAW at"
    echo "       all. The base state already writes SP_VS_PARAM_REG inside a"
    echo "       3-dword block from 0x22c4 (:7427); this per-draw write is the"
    echo "       only thing in the file that touches the VS output declaration"
    echo "       mid-ring. Test: emit the four words ONCE at init, not per draw."
else
    echo "    NEITHER -- no panic, no wedge, and the band did not land."
    echo "    A null about the boot: classify it by SESSION COUNT before"
    echo "    concluding anything."
fi
echo
echo "=== b611 done. $L is the evidence; b610's is out/b610-live.log ==="
