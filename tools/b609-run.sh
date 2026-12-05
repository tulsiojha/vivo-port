#!/bin/bash
#
# b609 -- ONE FIELD: A_REGID 8 -> 4. The varying is exported from r2, and
#         nothing in this driver writes r2.
#
# THE DEFECT, DERIVED FROM THE REFERENCE AND CALIBRATED BY A MEASUREMENT
#
#   a3xx.xml:1346-1354, SP_VS_OUT[i]:
#
#       A_REGID     low 0  high 7    type a3xx_regid
#       A_HALF      pos 8
#       A_COMPMASK  low 9  high 12
#
#   The value this driver has emitted since b603 is 0x00000608. Decomposed:
#
#       A_REGID    = 0x608 & 0xff        = 8
#       A_HALF     = (0x608 >> 8) & 1    = 0
#       A_COMPMASK = (0x608 >> 9) & 0xf  = 3   (x and y -- correct)
#
#   So the mask is right and the REGISTER IS 8. The comment beside it said
#   "0x608 = A_COMPMASK 0x6 | A_REGID 4<<8", which puts the two fields in each
#   other's bit positions and does not even produce 0x608.
#
#   What 8 MEANS is not a guess. b392 measured it (:11030, :18097): with
#   SP_FS_MRT[0].REGID 0 the store read r0, and with 4 it read r1 -- the store
#   followed the field. So a3xx_regid is (num << 2) | comp, and:
#
#       regid(0,0) = 0   -> r0     (SP_VS_PARAM_REG.POSREGID, correct)
#       regid(1,0) = 4   -> r1     (what this build now writes)
#       regid(2,0) = 8   -> r2     (what every build since b603 wrote)
#
#   `kIr3FetchVertex` writes r0.x, r0.y, r0.z, r0.w. It READS r1. So r2 is a
#   register no instruction in the vertex program produces, and SP_VS_OUT[0]
#   has been asking the VPC to interpolate it.
#
# WHY THAT IS THE WEDGE'S SHAPE
#
#   b608 kept this wiring and put the named FS back, and wedged exactly as
#   b605 did:
#
#       fences 3/4, rbbm 0xe1484003, busy CP_ME,CP_NRT,PC_DCALL,VPC,SP,HLSQ
#       fault 0x00000000  int0 0x00000000     <- no fault at all
#       rptr frozen at 8400 while wptr climbs to 9914
#
#   No fault, and the interpolator busy. That is a WAIT, not a rejection: the
#   VPC was asked to fill a varying from a register that is never written and
#   never signals completion. Every later draw then reports `fences 0/4` and
#   `first 0xcdcdcdcd`, because the ring never advances past it.
#
# WHAT b609 CHANGES -- EXACTLY ONE CONSTANT
#
#   vsOut 0x00000608 -> 0x00000604. Same A_COMPMASK 3, same A_HALF 0, same
#   TOTALVSOUTVAR 1, same VPC_DST 8, same PRIMVTX 0x241, same named FS as
#   b608, no scale, no new instruction, no new string.
#
# THE IDENTIFICATION PROBLEM
#
#   b609 is STRING-IDENTICAL TO b608 AND TO b605: 0x604 is a code constant,
#   not a string, so no string check can see this change. **The sha256 is the
#   whole identity.**
#     b609 = bf658d041e25eeb4b199c9df3f43b8b07889b6f8dcc4a480cbd9f06ad2f9ad66
#     b608 = 304ae4ffbd1904caba2a6cb4f6539f7dbcd3a2e292913e4ffb308ead5d21f014
#     b605 = 5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071
#   Flashing b608 or b605 by mistake would reproduce the KNOWN WEDGE and look
#   exactly like a b609 result. That is the worst outcome available here, so
#   the preflight refuses both by hash, and the capture's own `b603 LINK`
#   line is then checked: it prints vsOut, and it must read 0x00000604. If it
#   reads 0x00000608 the image was not b609 no matter what was flashed.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b609 BOOTS and the band's draws retire (`landed 4`, `fences 4/4`, rptr
#   moving past 8400, no `fences 0/4`)
#     -> A_REGID 8 named r2, nothing wrote r2, and (num<<2)|comp is confirmed
#        by measurement for the second time. The wiring is then CORRECT and
#        the only thing still untested is `ldlv` itself -- which is b610, and
#        which this build cannot answer because the FS here is the named one.
#
#   b609 WEDGES identically (fences 3/4, rptr 8400)
#     -> 8 was already r1 and this reading of a3xx_regid is WRONG. The wedge
#        is then not the exported register, and the next place to look is
#        TOTALVSOUTVAR, or whether the VPC will accept a register the fetch
#        wrote rather than one an instruction wrote -- the latter would cost a
#        sixth vertex instruction and break the length invariant.
#
#   b609 PANICS
#     -> a new fault. Record it; do not explain it from this build.
#
# HOW TO READ IT WITHOUT TRUSTING A VERDICT
#
#   `landed`, the control's `fences` count, and whether rptr moves. NOT
#   `changed`: the FS is the named program, so a flat colour is the expected
#   reading and verdict (K) must not be run on this capture.
#
TAG="${1:-b609}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b609-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b609-preflight.strings
    local want_sha="bf658d041e25eeb4b199c9df3f43b8b07889b6f8dcc4a480cbd9f06ad2f9ad66"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b609)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        304ae4ff*) echo "   that is b608 -- it WEDGES and is string-identical" \
                        "to b609. Refusing." ;;
        5254d514*) echo "   that is b605 -- it WEDGES and is string-identical" \
                        "to b609. Refusing." ;;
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

echo "=== b609: A_REGID 8 -> 4, the varying exported from r2 corrected to r1 ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b609.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b609.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b609.log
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
# THE SECOND IDENTITY CHECK: the capture prints the field it wrote.
VSOUT=$(grep -a 'b603 LINK VS_OUT0' "$L" | head -1 |
        sed 's/.*VS_OUT0 0x\([0-9a-f]*\).*/\1/')
echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    'b584 C arm 3'       : $A"
echo "    b603 VAR / LINK      : $V / $L2"
echo "    VS_OUT0 as written   : ${VSOUT:-<absent>}   (b609 must print 00000604)"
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
if [[ -n "$VSOUT" && "$VSOUT" != "00000604" ]]; then
    echo "    THE IMAGE WAS NOT b609. VS_OUT0 read 0x$VSOUT, not 0x00000604,"
    echo "    so the field under test did not move. Nothing below this line is"
    echo "    a b609 result -- reflash the hash named in the preflight."
elif (( P > 0 )); then
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build. The scale is absent here, so this is not b603."
elif (( LAND4 >= 2 )) && (( F04 == 0 )) && (( FROZEN == 0 )); then
    echo "    DREW -- the band's draws retired and the ring advanced."
    echo "    -> A_REGID 8 named r2, nothing wrote r2, and (num<<2)|comp is"
    echo "       confirmed by measurement a second time. THE WIRING IS NOW"
    echo "       CORRECT and must not be touched again."
    echo "    -> what remains untested is 'ldlv' alone, because this build"
    echo "       carries the named FS. That is b610, and it needs the scale"
    echo "       too -- delivered without panicking, which is still unsolved."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    STILL WEDGED -- fences 3/4 and/or rptr frozen, exactly as b608."
    echo "    -> CORRECTION, written after the run: this branch used to say"
    echo "       '8 was already r1 and this reading of a3xx_regid is WRONG'."
    echo "       The capture does not show that. It shows 4 and 8 behave the"
    echo "       SAME, and both are registers no instruction writes -- so the"
    echo "       result is equally consistent with the encoding being right."
    echo "       b392's measurement (REGID 0 read r0, 4 read r1) still favours"
    echo "       (num<<2)|comp, and this boot cannot overturn it."
    echo "    -> what IS established: the wedge does not depend on WHICH"
    echo "       register is exported. Two readings survive:"
    echo "         (a) the VPC refuses any register the VS does not WRITE, so"
    echo "             r1 and r2 both fail and the VS must write one -- six"
    echo "             instructions, length invariant broken;"
    echo "         (b) the export is not the wedge, and another field of the"
    echo "             wiring is. a3xx.xml:1072-1078 documents STRIDE_IN_VPC"
    echo "             as 'ALIGN(next_outloc - 8, 4) / 4 (but, in cases where"
    echo "             you'd expect 1, the blob driver uses 2 ... minimum of"
    echo "             2)'. This driver wrote 1. Test that first: one field."
else
    echo "    NEITHER -- no panic, no wedge, and the band did not land."
    echo "    A null about the boot: classify it by SESSION COUNT before"
    echo "    concluding anything."
fi
echo
echo "=== b609 done. $L is the evidence; b608's is out/b608-live.log ==="
