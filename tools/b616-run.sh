#!/bin/bash
#
# b616 -- TELL THE VPC THE VARYING EXISTS TOO.
#
# WHAT b615 MEASURED, AND THE ONE THING IT DID NOT
#
#   b615 WEDGED, as predicted: PARAM 0x0010FC00 (TOTALVSOUTVAR 1, PSIZEREGID
#   0xFC) stalls the pipe, so PSIZEREGID is exonerated and the varying count is
#   the wedge. But the onset is the finding:
#
#       b612  PSIZEREGID 0x00  VSOUTVAR 1  -> 306 retires, fails at RPTR 8324
#       b615  PSIZEREGID 0xFC  VSOUTVAR 1  -> 306 retires, fails at RPTR 8324
#       b614  PSIZEREGID 0xFC  VSOUTVAR 0  -> 332 retires, never fails
#
#   Same fence 0x500004e8, same RPTR, same start/w, same count -- and b614
#   crosses that exact position and retires 26 more times. So a declaration
#   that is fatal only after 306 repetitions is a RESOURCE CONSUMED PER DRAW,
#   not a parse-time rejection.
#
#   b615 could not say WHY the resource runs out, because it only moved one
#   side of the contract. The SP was told "one varying out"; the interpolator
#   was told "none":
#
#       VPC_ATTR 0x2280  TOTALATTR          bits 0:8   = 0
#       VPC_PACK 0x2281  NUMFPNONPOSVAR     bits 8:15  = 0
#                        NUMNONPOSVSVAR     bits 16:23 = 0
#
#   a3xx.xml:1224-1230 says the two PACK fields are "always seem to be set to
#   same as TOTALATTR". A VPC asked to interpolate into no slot, per draw, is
#   the shape of a leak -- and `fault 0 int0 0` + `me=0x20000000` + `parked at
#   CP_WAIT_FOR_IDLE` is a WAIT, which is what an unfillable slot looks like.
#
# WHAT b616 CHANGES -- ONE SIDE, ONE DRAW
#
#   VPC_ATTR's two dwords become TOTALATTR 1 and VPC_PACK 0x00010100, applied
#   ONLY to the band draw through `gOP2BandVar` (the same ternary shape every
#   build from b605 to b612 booted with). TOTALVSOUTVAR stays 1, PSIZEREGID
#   stays 0xFC, the four writes and b612's shape stay. A global change would
#   tell the whole 120-arm sweep it has a varying it never declares -- the
#   mirror of the fault being fixed.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b616 RETIRES PAST 306 and never shows `fences 3/4`
#     -> the count is the contract: the SP and the VPC must be told the same
#        number, and the varying now exists end to end -- declared in the SP,
#        exported from r0, interpolated by the VPC. That is the first
#        interpolated value this driver has ever produced.
#     -> then the question is whether it INTERPOLATES: the export is r0, the
#        clip position, so the UV should vary across x. A flat colour with a
#        declared varying means the slot exists but nothing fills it.
#
#   b616 DIES AT 306 ANYWAY (`fences 3/4`, `rptr 8400`)
#     -> the VPC count is not the whole contract. Next: VPC_VARYING_INTERP /
#        PS_REPL, which this driver never writes and whose repl enum has no
#        zero value.
#
#   b616 PANICS
#     -> record it as a new outcome. Do not explain it from this build.
#
# THE CRITERION IS A NUMBER, AND THAT IS THE CORRECTION THIS ROUND CARRIES
#
#   "It boots" is satisfied by the very draw at which it dies: 306 draws is a
#   boot and it is also the failure. So the bar is b614's own -- MORE THAN 306
#   control retires, and zero `fences 3/4`. The b615 runner's `LAND4 >= 2`
#   branch would have called a build that dies at 306 a success had the
#   `fences 3/4` count not caught it by luck.
#
# THE IDENTIFICATION
#
#   b616 = 00a628e4783de2c638b51bdc27bdfd78d42cc6c17115726706fc4ddcb8b51f3b
#   b615 = 35100c8672cc1840a62cfb8c66f7d97358624561ed8d40ef515d4f0c450bc6f6  (WEDGES at 306)
#   b614 = 33f8853f46e856b1beb016f96a0bd69c5f8908d1aa53f2ef22f1022fd8f739d4  (the baseline)
#   b613 = 4954aa92a7d091c082c1240aeceff9c0de388da2ce2878df7ab68b256b4457e0  (PANICS)
#   b612 = dd56d708a1f63194061dc4a0f863e2e2abc7d2fbeeb26e9cd48ad6a8240675b7  (WEDGES at 306)
#
#   The capture identifies itself twice: the b616 marker on the LINK line, and
#   the PARAM word it prints (0x0010fc00 -- the varying is still declared, only
#   the VPC side moved).
#
TAG="${1:-b616}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b616-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b616-preflight.strings
    local want_sha="00a628e4783de2c638b51bdc27bdfd78d42cc6c17115726706fc4ddcb8b51f3b"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b616)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        35100c86*) echo "   that is b615 -- it WEDGES at draw 306. Refusing." ;;
        33f8853f*) echo "   that is b614 -- the baseline, and it has no VPC" \
                        "count. Refusing." ;;
        4954aa92*) echo "   that is b613 -- it PANICS. Refusing." ;;
        dd56d708*) echo "   that is b612 -- it WEDGES at draw 306. Refusing." ;;
        1ba9793b*|f9d7b383*|bf658d04*|304ae4ff*|5254d514*)
                   echo "   that build WEDGES. Refusing." ;;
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

    # b616's own marker -- this build is identifiable from the capture.
    if ! grep -qF "b616: VPC told TOTALATTR/NUMNONPOSVSVAR 1" "$dump"; then
        echo "!! no b616 marker in the image -- this is not b616."; bad=1; fi
    # AND the build it replaces must be ABSENT, or the marker proves nothing.
    if grep -qF "b615: TOTALVSOUTVAR 1, PSIZEREGID 0xFC" "$dump"; then
        echo "!! the b615 marker is STILL in this image -- two LINK lines," \
             "and the capture cannot say which one ran."; bad=1; fi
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
    echo "    preflight: sha256 is b616's; VAR+LINK IN, SCALE OUT, b615 marker OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "               The hash is the whole identity, and the capture's own"
    echo "               PARAM word (0x0010fc00) is the second check."
    return 0
}

echo "=== b616: VPC told the varying exists (TOTALATTR/NUMNONPOSVSVAR 1) ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b616.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b616.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b616.log
fi
fb "$FB" reboot >/dev/null 2>&1
L="/tmp/${TAG}-live.log"
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L")
P=$(grep -ac 'OP2 PANIC' "$L")
V=$(grep -ac 'b603 VAR' "$L")
L2=$(grep -ac 'b603 LINK' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
F04=$(grep -ac 'fences 0/4' "$L")
F34=$(grep -ac 'control: fences 3/4' "$L")
FROZEN=$(grep -a 'control: fences' "$L" | grep -ac 'rptr 8400')
LAND4=$(grep -ac 'b587 M3 surface.*landed 4' "$L")
# THE SECOND IDENTITY CHECK: the capture prints the word it wrote.
VSOUT=$(grep -a 'b603 LINK VS_OUT0' "$L" | head -1 |
        sed 's/.*VS_OUT0 0x\([0-9a-f]*\).*/\1/')
PARAM=$(grep -a 'b603 LINK' "$L" | head -1 | sed 's/.*PARAM 0x\([0-9a-f]*\).*/\1/')
# THE INTERPOLATION WITNESS: how many DISTINCT dwords the control page holds.
# 1 distinct = flat. More than 1, with no clip in this build, = the varying
# arrived and is being interpolated across the draw.
DIST=$(grep -a 'control histogram:' "$L" | tail -1 |
       sed 's/.*: \([0-9]*\) distinct.*/\1/')
echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b603 VAR / LINK      : $V / $L2"
echo "    PARAM as written     : ${PARAM:-<absent>}   (b616 must print 0010fc00)"
echo "    VS_OUT0 as written   : ${VSOUT:-<absent>}   (must print 00000600)"
echo "    CONTROL RETIRES      : $RET   (b615/b612: 306 -- the bar is >306)"
echo "    control fences 3/4   : $F34   (the wedge's own signature)"
echo "    control fences 0/4   : $F04"
echo "    'rptr 8400' (frozen) : $FROZEN"
echo "    band draws landed 4  : $LAND4"
echo "    control page distinct: ${DIST:-<absent>}   (1 = flat, >1 = interpolating)"
echo
echo "=== the ring: does the read pointer move? ==="
grep -a 'control: fences' "$L" | sed 's/.*rbbm \([^ ]*\) busy.*rptr \([0-9]*\) wptr \([0-9]*\)/rbbm \1 rptr \2 wptr \3/' | tail -6 | sed 's/^/      /'
echo
echo "=== reading it ==="
# THE MARKER CHECK MUST NOT FIRE ON A DEAD BOOT. The marker is printed on the
# band path; a build that panics before the band cannot print it, and its
# absence is then NOT evidence of a wrong image (b613's lesson).
echo
if [[ -z "$PARAM" && "$P" == "0" && "$V" -gt 0 ]]; then
    echo "    THE IMAGE MAY NOT BE b616: the band path ran ($V VAR lines) but no"
    echo "    link line was printed. Treat the result as unverified."
elif [[ -n "$PARAM" ]] && ! grep -aq "b616: VPC told TOTALATTR/NUMNONPOSVSVAR 1" "$L"; then
    echo "    THE IMAGE WAS NOT b616. It printed a link line WITHOUT the b616"
    echo "    marker, so nothing below is a b616 result."
elif [[ -n "$PARAM" && "$PARAM" != "0010fc00" ]]; then
    echo "    THE IMAGE WAS NOT b616. PARAM read 0x$PARAM, not 0x0010fc00, so"
    echo "    the varying was not declared and the VPC count is untested."
elif (( P > 0 )); then
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    IT DIED -- $RET retires, \`fences 3/4\` x$F34, frozen rptr x$FROZEN."
    if (( RET == 306 )); then
        echo "    AND AT THE SAME DRAW AS b612/b615: the VPC count is NOT the"
        echo "    whole contract."
    else
        echo "    AND AT A DIFFERENT DRAW ($RET, not 306): the count MOVED the"
        echo "    failure, so the declared slot is part of the mechanism. Say"
        echo "    where it moved to before naming a cause."
    fi
    echo "    -> next: VPC_VARYING_INTERP / PS_REPL, never written by this"
    echo "       driver, and the repl enum has no zero value."
    echo "    -> and note WHAT this rules out: the interpolator was told the"
    echo "       same number as the SP and still starved, so the resource being"
    echo "       consumed is not the declared slot count."
elif (( RET > 306 )); then
    echo "    IT RETIRED PAST 306 -- $RET control retires, no \`fences 3/4\`, no"
    echo "    frozen rptr. THE VPC COUNT WAS THE MISSING HALF: the SP and the"
    echo "    interpolator are now told the same number, and the varying exists"
    echo "    end to end -- declared, exported from r0, interpolated."
    echo "    -> b614's ceiling was 332 in the same window; $RET is the new bar."
    echo "    -> NOW the interesting question: the control page holds" \
         "${DIST:-?} distinct dwords."
    echo "       The export is r0 (the clip position), so a working varying"
    echo "       must make the UV VARY across x. More than one distinct value"
    echo "       with no clip in this build IS the first interpolated value"
    echo "       this driver has produced; a single value means the slot"
    echo "       exists and nothing fills it -- next is VPC_VARYING_INTERP /"
    echo "       PS_REPL, which this driver never writes."
else
    echo "    NEITHER -- no panic, no wedge, and $RET retires."
    echo "    A null about the BOOT, not about the varying: classify it by"
    echo "    SESSION count and the last timer tick before concluding anything."
    echo "    (A short run is not a partial win -- it is usually a shorter"
    echo "    window. b614 reached 332 in the same 240 s.)"
fi
echo
echo "=== b616 done. $L is the evidence; b615's is /tmp/b615-live.log ==="
