#!/bin/bash
#
# b610 -- STRIDE_IN_VPC 2. The field the formula says is 1 and the blob never
#         writes as 1.
#
# WHAT b609 SETTLED, AND WHAT IT DID NOT
#
#   b609 changed SP_VS_OUT[0].A_REGID from 8 to 4 -- regid(2,0) = r2, which no
#   instruction writes, to regid(1,0) = r1, which the vertex fetch wrote. The
#   capture confirms the field moved:
#
#       b603 LINK VS_OUT0 0x00000604 ... PRIMVTX 0x241
#
#   and the wedge was IDENTICAL: rptr frozen at 8400, fences 3/4 twice, 30 x
#   `fences 0/4`, 1 draw landed and 11 did not, fault 0x00000000 int0
#   0x00000000, busy VPC,SP,HLSQ.
#
#   So the wedge DOES NOT DEPEND ON WHICH REGISTER IS EXPORTED. It does not
#   follow that the regid reading was wrong -- both 4 and 8 name registers no
#   INSTRUCTION writes, so both are consistent with the encoding being right.
#   Two readings survive:
#
#     (a) the VPC refuses any register the vertex shader does not WRITE, and
#         r1 and r2 both fail. The fix costs a sixth vertex instruction and
#         breaks the 5-instruction length invariant every swap since b514
#         depends on.
#     (b) the export is not the wedge at all, and another field of the wiring
#         is.
#
# WHY (b) IS TESTED FIRST, AND WITH THIS FIELD
#
#   a3xx.xml:1072-1078, PC_PRIM_VTX_CNTL:
#
#       STRIDE_IN_VPC: ALIGN(next_outloc - 8, 4) / 4
#       (but, in cases where you'd expect 1, the blob driver uses 2,
#        so possibly 0 (no varying) or minimum of 2)
#
#   The formula gives 1 for one varying at OUTLOC 8: next_outloc 12,
#   ALIGN(12-8,4)/4 = 1. This driver wrote the formula's answer, 0x241.
#
#   The reference then says the blob driver does NOT: 0 for no varying, and a
#   MINIMUM OF 2 otherwise. A field whose legal values are {0} U [2,31] was
#   handed 1. A VPC that cannot assemble its varying block WAITS -- which is
#   the signature exactly: no fault, VPC/SP/HLSQ busy, rptr frozen.
#
#   And it explains the invariance b609 measured: a wrong stride is wrong for
#   every register, so correcting A_REGID could not have helped.
#
# WHAT b610 CHANGES -- EXACTLY ONE FIELD
#
#   A306_D4_PRIMVTX_FD3_VARYING 0x241 -> 0x242. STRIDE_IN_VPC is bits 0:4, so
#   POLYMODE_FRONT/BACK_PTYPE at 5:7 and 8:10 are untouched, and every draw
#   without gOP2BandVar keeps 0x240. No new string, no new instruction, no
#   scale, same named FS as b608 and b609.
#
# THE IDENTIFICATION PROBLEM
#
#   b610 is STRING-IDENTICAL to b609, b608 and b605. **The sha256 is the whole
#   identity**, and the capture's own LINK line is the second check: it prints
#   VS_OUT0 and PRIMVTX, and b610 must read 0x00000604 and 0x242.
#     b610 = f9d7b3836f4d51d6c136bf1678e9b7877e30b921d16314eb029281f407bde9c6
#     b609 = bf658d041e25eeb4b199c9df3f43b8b07889b6f8dcc4a480cbd9f06ad2f9ad66
#     b608 = 304ae4ffbd1904caba2a6cb4f6539f7dbcd3a2e292913e4ffb308ead5d21f014
#     b605 = 5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071
#   Flashing any of the three would reproduce the KNOWN WEDGE and look like a
#   b610 result. All three are refused by hash.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b610 BOOTS and the band's draws retire (landed 4, fences 4/4, rptr past
#   8400, no `fences 0/4`)
#     -> STRIDE_IN_VPC was the wedge. The reference's note is the finding: the
#        formula's answer 1 is not a value the hardware accepts, and the blob
#        uses 2. The wiring is then correct, the varying EXISTS, and what is
#        left is `ldlv` (the FS) and the scale -- which is still unsolved,
#        because the scale is separately fatal in drawPrepare().
#
#   b610 WEDGES identically
#     -> the stride is not it either, and (a) is the surviving reading: the
#        VPC wants a register an INSTRUCTION wrote. That costs a sixth vertex
#        instruction; the invariant break must be named before it is spent.
#
#   b610 PANICS
#     -> a new fault, recorded as one.
#
# HOW TO READ IT WITHOUT TRUSTING A VERDICT
#
#   `landed`, the control's `fences` count, and whether rptr moves. NOT
#   `changed`: the FS here is the named program, so a flat colour is the
#   expected reading and verdict (K) must not be run on this capture.
#
TAG="${1:-b610}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b610-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b610-preflight.strings
    local want_sha="f9d7b3836f4d51d6c136bf1678e9b7877e30b921d16314eb029281f407bde9c6"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b610)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        bf658d04*) echo "   that is b609 -- it WEDGES and is string-identical" \
                        "to b610. Refusing." ;;
        304ae4ff*) echo "   that is b608 -- it WEDGES and is string-identical" \
                        "to b610. Refusing." ;;
        5254d514*) echo "   that is b605 -- it WEDGES and is string-identical" \
                        "to b610. Refusing." ;;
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
    echo "    preflight: sha256 is b609's; VAR+LINK IN, SCALE OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "               NOTE: b609 is string-identical to b608 and b605."
    echo "               The hash is the whole identity, and the capture's"
    echo "               own VS_OUT0 value is the second check."
    return 0
}

echo "=== b610: STRIDE_IN_VPC 1 -> 2, the value the blob never writes as 1 ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b610.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b610.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b610.log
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
echo "    VS_OUT0 as written   : ${VSOUT:-<absent>}   (b610 must print 00000604)"
echo "    PRIMVTX as written   : ${PVTX:-<absent>}      (b610 must print 242)"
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
    echo "    THE IMAGE WAS NOT b610. PRIMVTX read 0x$PVTX, not 0x242, so the"
    echo "    field under test did not move. Nothing below is a b610 result."
elif [[ -n "$VSOUT" && "$VSOUT" != "00000604" ]]; then
    echo "    THE IMAGE WAS NOT b610. VS_OUT0 read 0x$VSOUT, not 0x00000604."
elif (( P > 0 )); then
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build. The scale is absent here, so this is not b603."
elif (( LAND4 >= 2 )) && (( F04 == 0 )) && (( FROZEN == 0 )); then
    echo "    DREW -- the band's draws retired and the ring advanced."
    echo "    -> STRIDE_IN_VPC was the wedge. The finding is the reference's:"
    echo "       the formula's answer 1 is not a value the hardware accepts,"
    echo "       the blob uses a minimum of 2, and the field was handed 1."
    echo "    -> the varying now EXISTS. What is left is 'ldlv' (the FS, b611)"
    echo "       and the scale -- and the scale is still unsolved, because it"
    echo "       is separately fatal in drawPrepare() (b603/b606/b607)."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    STILL WEDGED -- fences 3/4 and/or rptr frozen, exactly as b609."
    echo "    -> the stride is not it either. (b) is dead and (a) survives:"
    echo "       the VPC wants a register an INSTRUCTION wrote, and a register"
    echo "       the fetch wrote is not enough. That costs a sixth vertex"
    echo "       instruction -- name the length-invariant break before"
    echo "       spending it, and re-derive the VS encoding from ref/ first."
    echo "    -> before that: the export is now the ONLY remaining difference"
    echo "       between a draw that retires and a draw that wedges. Removing"
    echo "       SP_VS_OUT[0] alone (keeping PRIMVTX 0x242 and VPC_DST) would"
    echo "       confirm the export is the wedge rather than the stride or"
    echo "       TOTALVSOUTVAR. That is one boot and it costs no instruction."
else
    echo "    NEITHER -- no panic, no wedge, and the band did not land."
    echo "    A null about the boot: classify it by SESSION COUNT before"
    echo "    concluding anything."
fi
echo
echo "=== b610 done. $L is the evidence; b609's is out/b609-live.log ==="
