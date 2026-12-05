#!/bin/bash
#
# b612 -- PRIMVTX back to 0x240, the four state words KEPT. The last untested
#         split in the varying wiring.
#
# WHERE FOUR BOOTS LEFT IT
#
#   Every draw that carries the varying wiring wedges the pipe, and every one
#   of them wedges IDENTICALLY:
#
#       b605  wiring, A_REGID 8, stride 1
#       b608  wiring, A_REGID 8, stride 1, named FS
#       b609  wiring, A_REGID 4 (r1), stride 1
#       b610  wiring, A_REGID 4 (r1), stride 2
#       b611  wiring, A_REGID 0 (r0, instruction-written), stride 2
#
#   all: `landed 4` x1, `landed 0` x11, `fences 0/4` x30, `fences 3/4` x2,
#   rptr frozen at 8400, fault 0x00000000 int0 0x00000000.
#
#   The control is b604, which has NO wiring: 7 reps, **14 of 14 band draws
#   retired**, 0 empty, rptr never frozen, at the same two heights. So the
#   wiring is causal, and the height is not a variable.
#
#   Three registers tried (r2, r1, r0 -- the last one written by an
#   instruction) and two strides (1, 2). NONE of them changes anything. So the
#   exported register is not the wedge and the stride's VALUE is not the wedge.
#
# WHAT IS LEFT -- EXACTLY TWO THINGS
#
#   The four state words (SP_VS_OUT[0], SP_VS_PARAM_REG, SP_VS_VPC_DST[0],
#   SP_FS_FLAT_SHAD_MODE_0), and PC_PRIM_VTX_CNTL being NONZERO in
#   STRIDE_IN_VPC. This build removes the second and keeps the first.
#
#   Why this direction: 0x240 is the value all 14 retiring band draws use, so
#   reverting to it is a KNOWN-GOOD state, not a second new one. Removing the
#   four instead would leave STRIDE_IN_VPC 2 describing varyings nothing
#   declares -- two faults at once, uninterpretable either way.
#
# A NOTE ON READING `busy`
#
#   Every stalled submission lists CP_ME,CP_NRT,PC_DCALL,VPC,SP,HLSQ,GPU_NOHC
#   -- that is the whole pipeline, and the log's own tail says "parked at
#   CP_WAIT_FOR_IDLE: the PIPE never went idle". **Reading "VPC and SP are
#   busy" as "the interpolator is the fault" is over-reading a global stall**,
#   and it is what sent three boots at the register field. The busy set does
#   not name a stage; only a test that removes one input does.
#
# THE IDENTIFICATION PROBLEM
#
#   b612 is STRING-IDENTICAL to all five. **The sha256 is the whole identity**;
#   the LINK line is the second check and must read VS_OUT0 0x00000600 and
#   PRIMVTX 0x240.
#     b612 = dd56d708a1f63194061dc4a0f863e2e2abc7d2fbeeb26e9cd48ad6a8240675b7
#     b611 = 1ba9793b587edeb636eeee93074ea2567703b95a7217de4d1e24a27f28f6a5d0
#     b610 = f9d7b3836f4d51d6c136bf1678e9b7877e30b921d16314eb029281f407bde9c6
#     b609 = bf658d041e25eeb4b199c9df3f43b8b07889b6f8dcc4a480cbd9f06ad2f9ad66
#     b608 = 304ae4ffbd1904caba2a6cb4f6539f7dbcd3a2e292913e4ffb308ead5d21f014
#     b605 = 5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b612 BOOTS and the band's draws retire
#     -> STRIDE_IN_VPC being NONZERO is the wedge, and that is why 1 and 2
#        both failed: both are nonzero. The VPC is told to collect varying
#        slots from a vertex stage that does not deliver them. The four words
#        are then innocent and must not be touched again.
#     -> what a nonzero stride needs is a vertex shader that hands over that
#        many slots -- a sixth instruction, with the length invariant
#        re-derived from A306_INSTRLEN and SP_VS_LENGTH_REG, not assumed.
#
#   b612 WEDGES identically
#     -> the four WRITES stall the pipe and this register is innocent. Then
#        bisect the four, starting with SP_VS_PARAM_REG: it is the only one
#        the base state also writes (:7427, in a 3-dword block from 0x22c4)
#        and the only one that clobbers a field b341 showed to be load-bearing
#        -- PSIZEREGID 0xFC -> 0, "point size lives in r0.x", which is the
#        clip position's x and negative.
#
#   b612 PANICS -> a new fault, recorded as one.
#
# HOW TO READ IT WITHOUT TRUSTING A VERDICT
#
#   `landed`, the control's `fences` count, and whether rptr moves. NOT
#   `changed`: the FS is the named program, so a flat colour is expected and
#   verdict (K) must not be run on this capture.
#
TAG="${1:-b612}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b612-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b612-preflight.strings
    local want_sha="dd56d708a1f63194061dc4a0f863e2e2abc7d2fbeeb26e9cd48ad6a8240675b7"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b612)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        1ba9793b*) echo "   that is b611 -- it WEDGES and is string-identical" \
                        "to b612. Refusing." ;;
        f9d7b383*) echo "   that is b610 -- it WEDGES and is string-identical" \
                        "to b612. Refusing." ;;
        bf658d04*) echo "   that is b609 -- it WEDGES and is string-identical" \
                        "to b612. Refusing." ;;
        304ae4ff*) echo "   that is b608 -- it WEDGES and is string-identical" \
                        "to b612. Refusing." ;;
        5254d514*) echo "   that is b605 -- it WEDGES and is string-identical" \
                        "to b612. Refusing." ;;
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
    echo "    preflight: sha256 is b612's; VAR+LINK IN, SCALE OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "               NOTE: b612 is string-identical to the other five."
    echo "               The hash is the whole identity, and the capture's"
    echo "               own VS_OUT0 value is the second check."
    return 0
}

echo "=== b612: PRIMVTX back to 0x240, the four state words kept ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b612.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b612.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b612.log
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
echo "    PRIMVTX as written   : ${PVTX:-<absent>}      (b612 must print 240)"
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
if [[ -n "$PVTX" && "$PVTX" != "240" ]]; then
    echo "    THE IMAGE WAS NOT b612. PRIMVTX read 0x$PVTX, not 0x240, so the"
    echo "    field under test did not move. Nothing below is a b612 result."
elif [[ -n "$VSOUT" && "$VSOUT" != "00000600" ]]; then
    echo "    THE IMAGE WAS NOT b612. VS_OUT0 read 0x$VSOUT, not 0x00000600."
elif (( P > 0 )); then
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build. The scale is absent here, so this is not b603."
elif (( LAND4 >= 2 )) && (( F04 == 0 )) && (( FROZEN == 0 )); then
    echo "    DREW -- the band's draws retired and the ring advanced."
    echo "    -> STRIDE_IN_VPC BEING NONZERO IS THE WEDGE. That is why 1 and 2"
    echo "       both failed: both are nonzero. The VPC is told to collect"
    echo "       varying slots from a vertex stage that does not deliver them,"
    echo "       and it waits -- no fault, pipe never idle."
    echo "    -> the four state words are INNOCENT and must not be touched."
    echo "    -> what a nonzero stride needs is a vertex shader that hands over"
    echo "       that many slots. That is a sixth instruction, and the length"
    echo "       invariant must be RE-DERIVED from A306_INSTRLEN and"
    echo "       SP_VS_LENGTH_REG, not assumed broken."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    STILL WEDGED -- fences 3/4 and/or rptr frozen, exactly as b611."
    echo "    -> the four WRITES stall the pipe; this register is innocent."
    echo "    -> bisect the four, starting with SP_VS_PARAM_REG: the only one"
    echo "       the base state also writes (:7427, 3-dword block from 0x22c4)"
    echo "       and the only one that clobbers a load-bearing field --"
    echo "       PSIZEREGID 0xFC -> 0, 'point size in r0.x', negative."
else
    echo "    NEITHER -- no panic, no wedge, and the band did not land."
    echo "    A null about the boot: classify it by SESSION COUNT before"
    echo "    concluding anything."
fi
echo
echo "=== b612 done. $L is the evidence; b611's is out/b611-live.log ==="
