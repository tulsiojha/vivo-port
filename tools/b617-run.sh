#!/bin/bash
#
# b617 -- THE INTERPOLATOR'S MODE TABLES, WHICH THIS DRIVER NEVER WROTE.
#
# WHERE b616 LEFT IT
#
#   b616 told the VPC the same count the SP was told (TOTALATTR 1, PACK
#   0x00010100) and the pipe stalled exactly as b615. The pre-registered
#   branch, taken: the count is not the contract.
#
#   §7.152 then removed the reading that "306 retires" was a budget. Three
#   free measurements: the ring wrapped three times over the failing address
#   (so it is not the address), the rptr progression is byte-identical across
#   b605/b608/b612/b615/b616 (so "306" and "8324" are one fact), and the
#   failure is the FIRST draw that carries the declaration --
#
#       retires AFTER the first `b603 VAR` line:  b614 26, b615 0, b616 0
#
#   so the stall is at the declaring draw, and always was.
#
# WHAT THE REFERENCE SAYS, NOW THAT IT IS ON DISK
#
#   ref/mesa-22.3.6/fd3_program.c, render pass, after VPC_ATTR/PACK:
#
#       VPC_VARYING_INTERP[0..3]   0x2282..0x2285   <- never written here
#       VPC_VARYING_PS_REPL[0..3]  0x2286..0x2289   <- never written here
#       SP_FS_FLAT_SHAD_MODE[0..1] 0x22e8/0x22e9    (written, 0)
#
#   The interpolator has a per-component mode table and this driver has never
#   written a word of it. b616 set the count and left the table alone.
#
# WHAT b617 CHANGES -- ONE PACKET, LONGER
#
#   The band draw's VPC_ATTR packet grows from 2 dwords to 10: ATTR, PACK,
#   INTERP[0..3], PS_REPL[0..3]. The registers are CONTIGUOUS, so this is a
#   LENGTH change on a call that already exists -- not a new call. That
#   matters: b603/b606/b607 (code added) and b613 (calls removed) all panicked
#   with x0 0xfffffff007005490; b608-b612 (immediates only) all booted. The
#   call count is unchanged.
#
#   The non-band path keeps count 2, so every other draw -- the whole 120-arm
#   sweep -- emits exactly what it emitted in b616. Only the band grows.
#
#   The values are ALL ZERO, and that is from the reference, not a guess:
#   a3xx_intp_mode's zero IS SMOOTH (the two components in compmask 3), and
#   fd3 leaves PS_REPL at zero for a varying that does not feed a point
#   coordinate. So this is not "write the right values" -- it is "write them
#   at all", and the question is whether the mode table's reset value is zero.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b617 RETIRES AFTER THE DECLARING DRAW
#     -> the mode table had never been latched and the VPC was interpolating
#        through whatever was there. The varying then exists end to end --
#        declared in the SP, exported from r0, mode-tabled, interpolated --
#        and the control page's distinct-dword count says whether it actually
#        varies across x (the export is r0, the clip position).
#
#   b617 STILL 0 RETIRES AFTER IT
#     -> the render-pass side is now COMPLETE and identical to the reference's
#        render pass. The remaining difference is the BINNING PASS, which is
#        where the varying DATA is produced and which this driver has never
#        run (`ENABLE_GMEM` clear, `BUF_BASE` a system address). The varying
#        is then not blocked by a register at all, and the next rung is
#        structural.
#
# THE CRITERION IS `retires after the first b603 VAR line`, AND IT IS NEW
#
#   b616's runner compared the ABSOLUTE retire count to 306. That number is
#   how many sweep draws precede the client's first present -- a schedule, not
#   a measurement (§7.152). The instrument that is actually about the
#   declaration is the count AFTER the first `b603 VAR` line, because that is
#   the first draw carrying it. b614: 26. b615: 0. b616: 0.
#
# THE IDENTIFICATION
#
#   b617 = 1255346477dd54f0a5c6d6df10836dc62c72c3a10bbd08338620d5772188815d  (the marker on the LINK line is the capture's own check)
#   b616 = 00a628e4783de2c638b51bdc27bdfd78d42cc6c17115726706fc4ddcb8b51f3b  (STALLS)
#   b615 = 35100c8672cc1840a62cfb8c66f7d97358624561ed8d40ef515d4f0c450bc6f6  (STALLS)
#   b614 = 33f8853f46e856b1beb016f96a0bd69c5f8908d1aa53f2ef22f1022fd8f739d4  (the baseline, VSOUTVAR 0)
#
TAG="${1:-b617}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b617-b1.img"
MARK="b617: VPC_ATTR+PACK+INTERP[0..3]+PS_REPL[0..3] in one 10-dword packet"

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
    local img="$1" bad=0 dump=/tmp/b617-preflight.strings
    local want_sha="1255346477dd54f0a5c6d6df10836dc62c72c3a10bbd08338620d5772188815d"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b617)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        00a628e4*) echo "   that is b616 -- it STALLS. Refusing." ;;
        35100c86*) echo "   that is b615 -- it STALLS. Refusing." ;;
        33f8853f*) echo "   that is b614 -- the baseline; no varying declared." \
                        "Refusing." ;;
        4954aa92*) echo "   that is b613 -- it PANICS. Refusing." ;;
        dd56d708*) echo "   that is b612 -- it STALLS. Refusing." ;;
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

    # b617's own marker -- this build is identifiable from the capture.
    if ! grep -qF "$MARK" "$dump"; then
        echo "!! no b617 marker in the image -- this is not b617."; bad=1; fi
    # AND every build it replaces must be ABSENT, or the marker proves nothing.
    local old
    for old in "b616: VPC told TOTALATTR/NUMNONPOSVSVAR 1" \
               "b615: TOTALVSOUTVAR 1, PSIZEREGID 0xFC"; do
        if grep -qF "$old" "$dump"; then
            echo "!! the old marker is STILL in this image: \"$old\""; bad=1; fi
    done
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
    echo "    preflight: sha256 is b617's; VAR+LINK IN, SCALE OUT, b615/b616 markers OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b617: VPC_VARYING_INTERP[0..3] + PS_REPL[0..3] in the VPC_ATTR packet ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b617.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b617.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b617.log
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
VSOUT=$(grep -a 'b603 LINK VS_OUT0' "$L" | head -1 |
        sed 's/.*VS_OUT0 0x\([0-9a-f]*\).*/\1/')
PARAM=$(grep -a 'b603 LINK' "$L" | head -1 | sed 's/.*PARAM 0x\([0-9a-f]*\).*/\1/')
DIST=$(grep -a 'control histogram:' "$L" | tail -1 |
       sed 's/.*: \([0-9]*\) distinct.*/\1/')

# THE INSTRUMENT THAT IS ABOUT THE DECLARATION: retires AFTER the first
# `b603 VAR` line. That draw is the first one carrying the varying, so this
# counts draws the pipe accepted AFTER the one that has been killing it.
# b614 26, b615 0, b616 0. The absolute count is a schedule (§7.152).
NAFTER=$(awk '/b603 VAR/{seen=1} seen && /all three tail packets returned/{n++} END{print n+0}' "$L")
FIRSTVAR=$(grep -an 'b603 VAR' "$L" | head -1 | cut -d: -f1)

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b603 VAR / LINK      : $V / $L2   (first VAR at line ${FIRSTVAR:-none})"
echo "    PARAM as written     : ${PARAM:-<absent>}   (must be 0010fc00 -- still declared)"
echo "    VS_OUT0 as written   : ${VSOUT:-<absent>}   (must be 00000600)"
echo "    RETIRES AFTER 1st VAR: ${NAFTER}   <-- THE CRITERION (b614 26, b615 0, b616 0)"
echo "    control retires, all : $RET   (a SCHEDULE, not the measurement)"
echo "    control fences 3/4   : $F34"
echo "    control fences 0/4   : $F04"
echo "    'rptr 8400' (frozen) : $FROZEN"
echo "    band draws landed 4  : $LAND4"
echo "    control page distinct: ${DIST:-<absent>}   (1 = flat, >1 = interpolating)"
echo
echo "=== the ring: does the read pointer move? ==="
grep -a 'control: fences' "$L" | sed 's/.*rbbm \([^ ]*\) busy.*rptr \([0-9]*\) wptr \([0-9]*\)/rbbm \1 rptr \2 wptr \3/' | tail -6 | sed 's/^/      /'
echo
echo "=== reading it ==="
echo
# A DEAD BOOT CANNOT PRINT THE MARKER, so its absence is not evidence of a
# wrong image (b613's lesson). The PARAM word is the second identity check.
if [[ -z "$PARAM" && "$P" == "0" && "$V" -gt 0 ]]; then
    echo "    THE IMAGE MAY NOT BE b617: the band path ran ($V VAR lines) but no"
    echo "    link line was printed. Treat the result as unverified."
elif [[ -n "$PARAM" ]] && ! grep -aqF "$MARK" "$L"; then
    echo "    THE IMAGE WAS NOT b617. It printed a link line WITHOUT the b617"
    echo "    marker, so nothing below is a b617 result."
elif [[ -n "$PARAM" && "$PARAM" != "0010fc00" ]]; then
    echo "    THE IMAGE WAS NOT b617. PARAM read 0x$PARAM, not 0x0010fc00, so"
    echo "    the varying was not declared and the mode tables are untested."
elif (( P > 0 )); then
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build."
    echo "    -> if the registers are b603's pair (x0 0xfffffff007005490), the"
    echo "       shape rule holds: a 10-dword array is a FRAME change, and the"
    echo "       next attempt must keep the frame at 2 dwords (static const"
    echo "       table, pointer selected by gOP2BandVar)."
elif (( V == 0 )); then
    echo "    THE BAND NEVER RAN ($V VAR lines). Nothing about the mode tables"
    echo "    was tested -- a null about the boot, not about the varying."
elif (( NAFTER > 0 )); then
    echo "    THE DECLARING DRAW RETIRED -- $NAFTER control retires after the"
    echo "    first \`b603 VAR\` line, where b615 and b616 had zero."
    echo "    -> THE MODE TABLE WAS THE OTHER HALF. The VPC was interpolating"
    echo "       through a table this driver had never written, and writing it"
    echo "       (with the reference's own zeros) released the pipe."
    echo "    -> the varying now exists end to end: declared in the SP,"
    echo "       exported from r0, mode-tabled, interpolated."
    echo "    -> NOW the value question: the control page holds" \
         "${DIST:-?} distinct dwords."
    echo "       The export is r0 (the clip position), so a working varying"
    echo "       VARIES across x. More than one distinct value with no clip in"
    echo "       this build is the first interpolated value this driver has"
    echo "       produced. A single value means the slot is filled with a"
    echo "       constant -- next is the VS writing a real varying."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    STILL 0 RETIRES AFTER THE DECLARING DRAW -- $RET total,"
    echo "    \`fences 3/4\` x$F34, frozen rptr x$FROZEN."
    echo "    -> THE RENDER-PASS SIDE IS NOW COMPLETE. Every register fd3 emits"
    echo "       for its render pass is emitted here, with fd3's values. What"
    echo "       is left is the BINNING PASS -- where the varying DATA is"
    echo "       produced, and which this driver has never run."
    echo "    -> that is a structural rung, not a register: it needs the VSC"
    echo "       buffers, a bin layout and the two-pass structure."
    echo "    -> do NOT spend another boot on a VPC register. The axis is"
    echo "       closed by this measurement."
else
    echo "    NEITHER -- no panic, no wedge, and $RET retires."
    echo "    A null about the BOOT: classify it by SESSION count and the last"
    echo "    timer tick before concluding anything."
fi
echo
echo "=== b617 done. $L is the evidence; b616's is /tmp/b616-live.log ==="
