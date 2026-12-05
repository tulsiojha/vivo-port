#!/bin/bash
#
# b613 -- A BINARY SPLIT OF THE FOUR STATE WORDS: VPC_DST and FLAT_SHAD out.
#
# WHAT b612 SETTLED
#
#   b612 reverted PC_PRIM_VTX_CNTL to 0x240 -- the value all 14 retiring band
#   draws use -- and kept the four state words. The capture confirms
#   `PRIMVTX 0x240` and the wedge is unchanged: landed 4 x1, landed 0 x11,
#   fences 0/4 x30, fences 3/4 x2, rptr 8400.
#
#   So PC_PRIM_VTX_CNTL is INNOCENT, and **the four writes are what stall the
#   pipe**. That is now the only suspect left, and it is a set of four.
#
# THE SPLIT
#
#   kept:      SP_VS_OUT[0]      0x22c7   vsOut   0x00000600  (r0.xy)
#              SP_VS_PARAM_REG   0x22c6   vsParam 0x00100000  (TOTALVSOUTVAR 1)
#   NOT sent:  SP_VS_VPC_DST[0]  0x22d0   vpcDst  8
#              SP_FS_FLAT_SHAD_MODE_0 0x22e8 flat  0
#
#   kept is the DECLARATION -- which register carries varying 0, and how many
#   varyings exist. Dropped is the destination and the interpolation mode,
#   which only mean anything once a declaration exists.
#
#   Two boots identify it either way:
#     b613 BOOTS  -> the wedge is VPC_DST or FLAT_SHAD. b614 adds FLAT_SHAD
#                    back and leaves VPC_DST out: boots names VPC_DST, wedges
#                    names FLAT_SHAD.
#     b613 WEDGES -> the wedge is vsOut or vsParam. b614 drops vsParam and
#                    keeps vsOut: boots names vsParam, wedges names vsOut.
#
#   One-at-a-time costs up to four boots and the first is as likely to be the
#   innocent half.
#
# A REAL IN-BAND IDENTITY, FOR ONCE
#
#   Every build from b605 to b612 was string-identical to its neighbours and
#   only the sha256 could tell them apart. b613 emits a NEW line:
#
#       b603 LINK VS_OUT0 0x00000600 PARAM 0x00100000 PRIMVTX 0x240
#            -- b613: VPC_DST and FLAT_SHAD NOT emitted
#
#   The runner checks that string AND the two values, so a wrong image is
#   caught by the capture itself rather than by the hash alone. It still
#   refuses the six wedging hashes by name.
#     b613 = 4954aa92a7d091c082c1240aeceff9c0de388da2ce2878df7ab68b256b4457e0
#     b612 = dd56d708a1f63194061dc4a0f863e2e2abc7d2fbeeb26e9cd48ad6a8240675b7
#     b611 = 1ba9793b587edeb636eeee93074ea2567703b95a7217de4d1e24a27f28f6a5d0
#     b610 = f9d7b3836f4d51d6c136bf1678e9b7877e30b921d16314eb029281f407bde9c6
#     b609 = bf658d041e25eeb4b199c9df3f43b8b07889b6f8dcc4a480cbd9f06ad2f9ad66
#     b608 = 304ae4ffbd1904caba2a6cb4f6539f7dbcd3a2e292913e4ffb308ead5d21f014
#     b605 = 5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b613 BOOTS -> VPC_DST or FLAT_SHAD is the wedge. Note what that would
#     mean: a varying declared with no destination, and the pipe is fine.
#     That is coherent -- the declaration is inert until something reads it.
#
#   b613 WEDGES -> the DECLARATION itself is fatal. Then vsOut vs vsParam is
#     b614, and if it is vsOut the reading is that declaring an export the
#     vertex shader never produces stalls the VPC no matter which register
#     it names -- which is consistent with r2, r1 and r0 all behaving alike.
#
#   b613 PANICS -> a new fault, recorded as one.
#
# HOW TO READ IT WITHOUT TRUSTING A VERDICT
#
#   `landed`, the control's `fences` count, and whether rptr moves. NOT
#   `changed`: the FS is the named program, so a flat colour is expected and
#   verdict (K) must not be run on this capture.
#
TAG="${1:-b613}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b613-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b613-preflight.strings
    local want_sha="4954aa92a7d091c082c1240aeceff9c0de388da2ce2878df7ab68b256b4457e0"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b613)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        dd56d708*) echo "   that is b612 -- it WEDGES. Refusing." ;;
        1ba9793b*) echo "   that is b611 -- it WEDGES. Refusing." ;;
        f9d7b383*) echo "   that is b610 -- it WEDGES. Refusing." ;;
        bf658d04*) echo "   that is b609 -- it WEDGES. Refusing." ;;
        304ae4ff*) echo "   that is b608 -- it WEDGES. Refusing." ;;
        5254d514*) echo "   that is b605 -- it WEDGES. Refusing." ;;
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

    # b613's own marker -- this build is identifiable from the capture.
    if ! grep -qF "b613: VPC_DST and FLAT_SHAD NOT emitted" "$dump"; then
        echo "!! no b613 marker in the image -- this is not b613."; bad=1; fi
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
    echo "    preflight: sha256 is b613's; VAR+LINK IN, SCALE OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "               NOTE: b613 emits a NEW link line naming the two" \
         "words it does not send -- the capture itself identifies it."
    echo "               The hash is the whole identity, and the capture's"
    echo "               own VS_OUT0 value is the second check."
    return 0
}

echo "=== b613: VPC_DST and FLAT_SHAD out, the declaration pair kept ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b613.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b613.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b613.log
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
# THE MARKER CHECK MUST NOT FIRE ON A DEAD BOOT. The marker is printed in the
# band path; a build that panics before the band cannot print it, and its
# absence is then NOT evidence of a wrong image. Gate the check on the band
# path having been reached at all -- this is the precondition the first
# version of this runner forgot, and it reported "THE IMAGE WAS NOT b613" for
# a boot that had simply died earlier.
if [[ -z "$VSOUT" && "$P" == "0" && "$V" -gt 0 ]]; then
    echo "    THE IMAGE MAY NOT BE b613: the band path ran ($V VAR lines) but"
    echo "    no link line was printed. Treat the result as unverified."
elif [[ -n "$VSOUT" ]] && ! grep -aq "b613: VPC_DST and FLAT_SHAD NOT emitted" "$L"; then
    echo "    THE IMAGE WAS NOT b613. It printed a link line WITHOUT the b613"
    echo "    marker, so nothing below is a b613 result."
elif [[ -n "$VSOUT" && "$VSOUT" != "00000600" ]]; then
    echo "    THE IMAGE WAS NOT b613. VS_OUT0 read 0x$VSOUT, not 0x00000600."
elif (( P > 0 )); then
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build. The scale is absent here, so this is not b603."
elif (( LAND4 >= 2 )) && (( F04 == 0 )) && (( FROZEN == 0 )); then
    echo "    DREW -- the band's draws retired and the ring advanced."
    echo "    -> THE WEDGE IS VPC_DST OR FLAT_SHAD. A varying declared with no"
    echo "       destination is inert, which is coherent: the declaration does"
    echo "       not cost anything until something reads it."
    echo "    -> b614: add FLAT_SHAD back, leave VPC_DST out. Boots names"
    echo "       VPC_DST; wedges names FLAT_SHAD. One boot, one answer."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    STILL WEDGED -- fences 3/4 and/or rptr frozen, exactly as b612."
    echo "    -> THE DECLARATION ITSELF IS FATAL: vsOut or vsParam."
    echo "    -> b614: drop vsParam, keep vsOut. Boots names vsParam; wedges"
    echo "       names vsOut."
    echo "    -> if it turns out to be vsOut, the reading is that declaring an"
    echo "       export the vertex shader never produces stalls the VPC no"
    echo "       matter which register it names -- which is exactly what r2,"
    echo "       r1 and r0 all behaving alike already suggested."
else
    echo "    NEITHER -- no panic, no wedge, and the band did not land."
    echo "    A null about the boot: classify it by SESSION COUNT before"
    echo "    concluding anything."
fi
echo
echo "=== b613 done. $L is the evidence; b612's is out/b612-live.log ==="
