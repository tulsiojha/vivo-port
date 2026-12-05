#!/bin/bash
#
# b615 -- SEPARATE THE TWO FIELDS b614 CHANGED AT ONCE.
#
# WHAT b614 DID, AND WHAT IT DID NOT SHOW
#
#   b614 DREW. PANIC 0, 14 of 14 band draws landed, 0 empty, 0 x `fences 0/4`,
#   0 x `fences 3/4`, ring advancing 10550 -> 12140. **A bootable baseline
#   exists for the first time since b605**, and the four state writes are
#   proved harmless in themselves.
#
#   But b614's own runner said "one immediate", and that was WRONG. PARAM went
#   0x00100000 -> 0x0000FC00, and those differ in TWO fields:
#
#       PSIZEREGID     bits  8:15   0x00 -> 0xFC
#       TOTALVSOUTVAR  bits 20:24   1    -> 0
#
#   Either could have removed the wedge. b614 cannot say which, and its runner
#   asserted one of them as fact -- corrected there, and this build is the
#   separation.
#
# WHAT b615 CHANGES -- ONE FIELD FROM b614
#
#   PARAM 0x0000FC00 -> 0x0010FC00. TOTALVSOUTVAR goes back to 1; PSIZEREGID
#   stays 0xFC. Everything else is b614's, including the four writes and
#   b612's shape.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b615 WEDGES identically
#     -> TOTALVSOUTVAR 1 is the wedge, and PSIZEREGID is exonerated by this
#        boot as well as by b341. The conclusion is then precise: declaring a
#        varying count of one stalls the pipe when the vertex stage hands none
#        over -- and the next question is what makes a count of one legal.
#     -> b341 is the supporting measurement: PSIZEREGID 0 makes a draw COVER
#        NOTHING BUT STILL RETIRE (b337/b340). It does not stall. So this is
#        the expected answer.
#
#   b615 BOOTS
#     -> PSIZEREGID 0 was the wedge. That CONTRADICTS b341's measurement and
#        must be explained before anything is built on it.
#     -> it would also mean the varying is declared AND the pipe runs, with
#        the export on r0 -- so the UV comes from the clip position and the
#        band should show a GRADIENT rather than one flat colour. If it does,
#        that is the first interpolated value this driver has ever produced.
#     -> check the map and `other`/`zero` split; do NOT run verdict (K), whose
#        prediction assumes the 16x16 toy page and the 1/w scale.
#
# THE IDENTIFICATION
#
#   b615 emits its own marker, and the LINK line prints PARAM, so the field
#   under test is visible in the capture:
#     b615 = 35100c8672cc1840a62cfb8c66f7d97358624561ed8d40ef515d4f0c450bc6f6
#     b614 = 33f8853f46e856b1beb016f96a0bd69c5f8908d1aa53f2ef22f1022fd8f739d4
#     b613 = 4954aa92a7d091c082c1240aeceff9c0de388da2ce2878df7ab68b256b4457e0  (PANICS)
#     b612 = dd56d708a1f63194061dc4a0f863e2e2abc7d2fbeeb26e9cd48ad6a8240675b7  (WEDGES)
#     b611 = 1ba9793b587edeb636eeee93074ea2567703b95a7217de4d1e24a27f28f6a5d0  (WEDGES)
#     b610 = f9d7b3836f4d51d6c136bf1678e9b7877e30b921d16314eb029281f407bde9c6  (WEDGES)
#     b609 = bf658d041e25eeb4b199c9df3f43b8b07889b6f8dcc4a480cbd9f06ad2f9ad66  (WEDGES)
#     b608 = 304ae4ffbd1904caba2a6cb4f6539f7dbcd3a2e292913e4ffb308ead5d21f014  (WEDGES)
#     b605 = 5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071  (WEDGES)
#
# HOW TO READ IT WITHOUT TRUSTING A VERDICT
#
#   `landed`, the control's `fences` count, whether rptr moves -- and, if it
#   boots, whether the band's colour VARIES ACROSS x. A flat colour with a
#   declared varying would mean the varying arrived but is not interpolating.
#
TAG="${1:-b615}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b615-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b615-preflight.strings
    local want_sha="35100c8672cc1840a62cfb8c66f7d97358624561ed8d40ef515d4f0c450bc6f6"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b615)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        33f8853f*) echo "   that is b614 -- it DREW, so flashing it would" \
                        "look like a b615 result with the wrong PARAM." \
                        "Refusing." ;;
        4954aa92*) echo "   that is b613 -- it PANICS. Refusing." ;;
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
    if ! grep -qF "b615: TOTALVSOUTVAR 1, PSIZEREGID 0xFC" "$dump"; then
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
    echo "    preflight: sha256 is b615's; VAR+LINK IN, SCALE OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "               NOTE: b613 emits a NEW link line naming the two" \
         "words it does not send -- the capture itself identifies it."
    echo "               The hash is the whole identity, and the capture's"
    echo "               own VS_OUT0 value is the second check."
    return 0
}

echo "=== b615: TOTALVSOUTVAR 1 with PSIZEREGID 0xFC ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b615.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b615.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b615.log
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
# absence is then NOT evidence of a wrong image. b613 taught this the hard
# way: its runner reported "THE IMAGE WAS NOT b613" for a boot that had
# simply died earlier.
#
# b615 has a SECOND in-band check: the LINK line prints PARAM, so the field
# under test is visible in the capture. If it reads 0000fc00 this is b614.
PARAM=$(grep -a 'b603 LINK' "$L" | head -1 | sed 's/.*PARAM 0x\([0-9a-f]*\).*/\1/')
echo "    PARAM as written     : ${PARAM:-<absent>}   (b615 must print 0010fc00)"
echo
if [[ -z "$VSOUT" && "$P" == "0" && "$V" -gt 0 ]]; then
    echo "    THE IMAGE MAY NOT BE b615: the band path ran ($V VAR lines) but"
    echo "    no link line was printed. Treat the result as unverified."
elif [[ -n "$VSOUT" ]] && ! grep -aq "b615: TOTALVSOUTVAR 1, PSIZEREGID 0xFC" "$L"; then
    echo "    THE IMAGE WAS NOT b615. It printed a link line WITHOUT the b615"
    echo "    marker, so nothing below is a b615 result."
elif [[ -n "$PARAM" && "$PARAM" != "0010fc00" ]]; then
    echo "    THE IMAGE WAS NOT b615. PARAM read 0x$PARAM, not 0x0010fc00, so"
    echo "    the field under test did not move."
elif (( P > 0 )); then
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build."
    echo "    -> if the registers are b603's pair, an IMMEDIATE-ONLY change"
    echo "       also panics and the shape argument is wrong."
elif (( LAND4 >= 2 )) && (( F04 == 0 )) && (( FROZEN == 0 )); then
    echo "    DREW with TOTALVSOUTVAR 1 -- the varying is DECLARED and the"
    echo "    pipe runs."
    echo "    -> PSIZEREGID 0 WAS THE WEDGE, which contradicts b341's"
    echo "       measurement that it covers nothing but retires. Explain that"
    echo "       before building on it."
    echo "    -> the export is on r0, so the UV comes from the clip position."
    echo "       Check whether the band's colour VARIES ACROSS x: a flat"
    echo "       colour means the varying arrived but is not interpolating."
    echo "    -> do NOT run verdict (K): its prediction assumes the 16x16 toy"
    echo "       page and the 1/w scale, neither of which is in this build."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    STILL WEDGED -- fences 3/4 and/or rptr frozen, exactly as b612."
    echo "    -> TOTALVSOUTVAR 1 IS THE WEDGE, and PSIZEREGID is now"
    echo "       exonerated by two independent measurements (b341 and this)."
    echo "    -> precise conclusion: declaring a varying count of one stalls"
    echo "       the pipe when the vertex stage hands none over. The next"
    echo "       question is what makes a count of one legal -- most likely a"
    echo "       vertex shader that actually produces the slot."
    echo "    -> the four writes and the shape are now KNOWN GOOD (b614); keep"
    echo "       them and change only immediates."
else
    echo "    NEITHER -- no panic, no wedge, and the band did not land."
    echo "    A null about the boot: classify it by SESSION COUNT before"
    echo "    concluding anything."
fi
echo
echo "=== b615 done. $L is the evidence; b614's is out/b614-live.log ==="
