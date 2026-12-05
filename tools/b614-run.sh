#!/bin/bash
#
# b614 -- PARAM at the base state's own value. One immediate, b612's shape.
#
# b613 PANICKED, AND THE PANIC IS THE FINDING
#
#   b613 removed VPC_DST and FLAT_SHAD from the four writes. It panicked with
#   b603/b606/b607's EXACT registers --
#
#       x0 0xfffffff007005490   x2 0xfffffff00760cc1c
#
#   -- immediately after an arm's verdict, the same place those three died.
#   A build with nothing to do with the scale reproduced the scale panic.
#
#   So the panic is not about the scale block at all. It is a LATENT fault
#   that any CODE-SHAPE change to this path triggers:
#
#       b603/b606/b607  added the scale block        PANIC
#       b613            removed two calls            PANIC
#       b608-b612       changed immediates only      BOOT
#
#   **Bisecting the four by removal is therefore impossible**: every "write
#   three instead of four" build changes the shape and dies before it can
#   answer anything. The only available axis is VALUES.
#
# WHAT b614 CHANGES -- ONE VALUE, AND IT IS THE KNOWN-GOOD ONE
#
#   SP_VS_PARAM_REG 0x00100000 -> 0x0000FC00, which is exactly what the base
#   state writes at :7427 (inside a 3-dword block from 0x22c4) and exactly
#   what all 14 retiring band draws in b604 use. The four writes are restored
#   so the call count, the register set and the frame are b612's, which boots.
#
#   The per-draw value 0x00100000 sets TOTALVSOUTVAR 1 and DROPS PSIZEREGID to
#   0 -- and b341 established that PSIZEREGID 0 means "the point size lives in
#   r0.x", the clip position's x, which is negative. The base value keeps
#   PSIZEREGID 0xFC, "no register".
#
# THE IDENTIFICATION
#
#   b614 emits its own marker: "-- b614: PARAM at the base state's value".
#     b614 = 33f8853f46e856b1beb016f96a0bd69c5f8908d1aa53f2ef22f1022fd8f739d4
#     b613 = 4954aa92a7d091c082c1240aeceff9c0de388da2ce2878df7ab68b256b4457e0  (PANICS)
#     b612 = dd56d708a1f63194061dc4a0f863e2e2abc7d2fbeeb26e9cd48ad6a8240675b7
#     b611 = 1ba9793b587edeb636eeee93074ea2567703b95a7217de4d1e24a27f28f6a5d0
#     b610 = f9d7b3836f4d51d6c136bf1678e9b7877e30b921d16314eb029281f407bde9c6
#     b609 = bf658d041e25eeb4b199c9df3f43b8b07889b6f8dcc4a480cbd9f06ad2f9ad66
#     b608 = 304ae4ffbd1904caba2a6cb4f6539f7dbcd3a2e292913e4ffb308ead5d21f014
#     b605 = 5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b614 BOOTS and the band's draws retire
#     -> the DECLARATION OF A VARYING COUNT is the wedge. Not the exported
#        register (r0/r1/r2 all alike), not the stride (1/2 alike), not
#        PRIMVTX, not the destination. What stalls the pipe is telling the
#        hardware that one varying exists when the vertex stage hands over
#        none. The next question is then what makes a count of one legal --
#        most likely a vertex shader that actually produces it.
#
#   b614 WEDGES identically
#     -> PARAM's value is not it either. The remaining values to doubt are
#        VPC_DST's 8 and A_COMPMASK's 3, both immediate-only changes.
#
#   b614 PANICS
#     -> the shape argument is wrong: an immediate-only change also panics,
#        which would make this function unbootable except at exactly b612's
#        bytes and would be a much larger finding than the varying.
#
# HOW TO READ IT WITHOUT TRUSTING A VERDICT
#
#   `landed`, the control's `fences` count, and whether rptr moves. NOT
#   `changed`: the FS is the named program, so a flat colour is expected and
#   verdict (K) must not be run on this capture.
#
TAG="${1:-b614}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b614-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b614-preflight.strings
    local want_sha="33f8853f46e856b1beb016f96a0bd69c5f8908d1aa53f2ef22f1022fd8f739d4"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b614)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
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
    if ! grep -qF "b614: PARAM at the base state" "$dump"; then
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
    echo "    preflight: sha256 is b614's; VAR+LINK IN, SCALE OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "               NOTE: b613 emits a NEW link line naming the two" \
         "words it does not send -- the capture itself identifies it."
    echo "               The hash is the whole identity, and the capture's"
    echo "               own VS_OUT0 value is the second check."
    return 0
}

echo "=== b614: PARAM at the base state value, the four writes restored ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b614.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b614.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b614.log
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
if [[ -z "$VSOUT" && "$P" == "0" && "$V" -gt 0 ]]; then
    echo "    THE IMAGE MAY NOT BE b614: the band path ran ($V VAR lines) but"
    echo "    no link line was printed. Treat the result as unverified."
elif [[ -n "$VSOUT" ]] && ! grep -aq "b614: PARAM at the base state" "$L"; then
    echo "    THE IMAGE WAS NOT b614. It printed a link line WITHOUT the b614"
    echo "    marker, so nothing below is a b614 result."
elif (( P > 0 )); then
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build."
    echo "    -> if the registers are b603's pair (x0 0xfffffff007005490, x2"
    echo "       0xfffffff00760cc1c), then an IMMEDIATE-ONLY change also"
    echo "       panics, the shape argument is wrong, and this function is"
    echo "       unbootable except at exactly b612's bytes. That would be a"
    echo "       far larger finding than the varying."
elif (( LAND4 >= 2 )) && (( F04 == 0 )) && (( FROZEN == 0 )); then
    echo "    DREW -- the band's draws retired and the ring advanced."
    echo "    -> CORRECTION, written after the run: this branch asserted that"
    echo "       'the declaration of a varying count is the wedge'. The boot"
    echo "       does not show that. PARAM went from 0x00100000 to 0x0000FC00,"
    echo "       and those differ in TWO fields, not one:"
    echo "         PSIZEREGID    bits 8:15   0x00 -> 0xFC"
    echo "         TOTALVSOUTVAR bits 20:24  1    -> 0"
    echo "       Either one could have removed the wedge, and this boot cannot"
    echo "       separate them. Calling it a one-immediate change was wrong."
    echo "    -> b615 separates them: PARAM 0x0010FC00, i.e. TOTALVSOUTVAR 1"
    echo "       WITH PSIZEREGID 0xFC. Boots names PSIZEREGID 0 as the wedge"
    echo "       (which would contradict b341's 'covers nothing but retires'"
    echo "       and would need explaining); wedges names TOTALVSOUTVAR 1,"
    echo "       which is consistent with b341 and with the whole ladder."
    echo "    -> what IS established here, firmly: the pipe runs with all four"
    echo "       writes present, so the writes themselves are harmless, and a"
    echo "       bootable baseline now exists. Do not change this function's"
    echo "       shape; only immediates are bootable."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    STILL WEDGED -- fences 3/4 and/or rptr frozen, exactly as b612."
    echo "    -> PARAM's value is not it either. The remaining values to doubt"
    echo "       are VPC_DST's 8 and A_COMPMASK's 3, both immediate-only."
else
    echo "    NEITHER -- no panic, no wedge, and the band did not land."
    echo "    A null about the boot: classify it by SESSION COUNT before"
    echo "    concluding anything."
fi
echo
echo "=== b614 done. $L is the evidence; b613's is out/b613-live.log ==="
