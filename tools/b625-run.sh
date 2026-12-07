#!/bin/bash
#
# b625 -- IS l[8] THE VARYING SPACE, AND DOES IT RAMP?
#
# THE PRECONDITION UNDER b624's CONCLUSION
#
#   b624 measured that l[0] is constant within a draw (left == mid on 4 of 4
#   rows) and differs between draws, and that reads as "the VPC does not
#   interpolate". That reading assumes l[0] IS the varying space. The driver's
#   own convention says it is not: SP_VS_VPC_DST is written as loc + 8, with
#   the comment "r0 is 0..3, the clip position is 4..7, so the first varying
#   slot is 8; the fragment stage's ldlv ... l[8] reads exactly this location".
#
#   Every boot from b618 to b624 read l[0]. b618 changed the offset from 8 to 0
#   deliberately and called l[0] "the cheap route"; its note that l[0..3]
#   "should already hold the interpolated position" was a hypothesis, never a
#   measurement. A per-draw constant is exactly what the vertex stage's
#   register file would look like.
#
# THE CHANGE IS ONE IMMEDIATE
#
#   0x02C00000 -> 0x02C00010 in kIr3FsVarCol, which is l[0] -> l[8] (OFF is
#   bits 1:13). Same five instructions, same length, same registers, same
#   state, same geometry. Nothing else moves.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   RAMPS    at least one row reads left != mid
#     -> the varying was always interpolated and seven boots read the wrong
#        address. M6.1 becomes the UV scale, then M6.2's descriptor.
#
#   FLAT, NON-EMPTY   left == mid and the value is not 0xff400000
#     -> the value is per-draw at the declared slot too. The interpolator
#        conclusion then stands at the address the declaration names.
#
#   slot8_empty   every row reads 0xff400000 at all three columns
#     -> slot 8 is empty WITHOUT a declaration, and b623 showed that WITH one
#        the pipe wedges. The gap is then structural: the varying needs a
#        declaration the VPC cannot survive.
#
TAG="${1:-b625}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b625-b1.img"
MARK="b625 SLOT-8"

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
    local img="$1" bad=0 dump=/tmp/b625-preflight.strings
    local want_sha="955d290b198fab073c332ff63202fcce37e887237b88122ff5c3415e2a787fdf"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b625)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        21b278d1*) echo "   that is b624 -- l[0] at three columns. Refusing." ;;
        esac
        return 1
    fi

    strings -a "$img" > "$dump" 2>/dev/null
    [[ -s "$dump" ]] || { echo "!! could not read $img"; return 1; }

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

    # --- THIS BUILD'S strings, present ---
    if ! grep -qF "$MARK" "$dump"; then
        echo "!! no b625 marker in the image -- this is not b625."; bad=1; fi
    if ! grep -qF "left 0x%08x mid 0x%08x right 0x%08x" "$dump"; then
        echo "!! the row line does not carry the three columns -- b624's reader"
        echo "   is not in this build, so flat and ramp are not separable."
        bad=1; fi
    # The band path and the varying state must still be b623's, or this is a
    # different experiment wearing b625's name.
    if ! grep -qF "b623 band %ux%u var %u" "$dump"; then
        echo "!! no b623 band marker -- the band path is not this build"; bad=1; fi
    if ! grep -qF "b623 SET COMPLETE VS_OUT0" "$dump"; then
        echo "!! no b623 wiring line -- the state under test is not b623's"
        bad=1; fi
    # --- THE PREVIOUS BUILD'S marker, absent. Both directions. ---
    if grep -qF "b624 COLUMN-PROBE" "$dump"; then
        echo "!! carries b624's init marker -- the init line was not replaced,"
        echo "   so the identity check cannot tell the two builds apart."
        bad=1; fi
    if grep -qF "b579 PROG at arm draw %u" "$dump"; then
        echo "!! the 'b579 PROG' write is still REACHABLE -- it would overwrite"
        echo "   the program under test. Refusing."; bad=1; fi
    if ! grep -qF "the DECLARED program (b621)" "$dump"; then
        echo "!! the F5 write does not name the declared program -- b621's"
        echo "   change did not survive. Refusing."; bad=1; fi
    local t
    for t in "b590 row %u x %u..%u ours %u zero %u other %u sent %u" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "%s histogram: %u distinct in %u changed dwords"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\""; bad=1; fi
    done

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b625's; SLOT-8 marker IN, three-column row"
    echo "               line IN, b623 state lines still IN, b624 init marker"
    echo "               OUT, probe write UNREACHABLE, F5 payload = DECLARED,"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b625: is l[8] the varying space, and does it ramp? ==="

L="/tmp/${TAG}-live.log"
if [[ "${RESLICE:-0}" == "1" ]]; then
    # FIRST, before the image check and before waiting for fastboot: a verdict
    # defect must not cost a boot, and a reslice must not depend on the phone.
    [[ -s "$L" ]] || { echo "!! RESLICE=1 but $L is absent or empty"; exit 2; }
    echo "    RESLICE=1 -- reading $L as it stands; nothing flashed, nothing captured"
else
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b625.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b625.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b625.log
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1
fi

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L" 2>/dev/null || echo 0)
P=$(grep -ac 'OP2 PANIC' "$L")
ROWS=$(grep -ac 'b590 row ' "$L")
ROWSV=$(grep -a 'b590 row ' "$L" | grep -ac 'left 0x')
BAND=$(grep -ac 'b623 band ' "$L")
WIRE=$(grep -ac 'b623 SET COMPLETE VS_OUT0' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
F34=$(grep -ac 'control: fences 3/4, want' "$L")
SENT=$(grep -a 'b590 row ' "$L" | grep -ac 'all sentinel')

# THE MEASUREMENT. Every row that printed values is compared left/mid/right.
# Only rows that actually carry content count: an all-sentinel row has no
# values and folding it in would dilute the population with rows the draw
# never reached (b578's "a blank frame is not a colour").
EQ=0; NE=0; BADR=0; FIRSTNE=""; ALLV=""
# POST-HOC, AND LABELLED AS SUCH: the pre-registered test was "three equal".
# A value that differs only at x = w-1 is the quad's last column, and a linear
# ramp MUST also differ at x = w/2 -- so left-vs-mid is the test that a ramp
# cannot pass. It is reported beside the pre-registered one, not instead of it,
# and the verdict token stays `mixed` because that is what was registered.
MIDNE=0
while IFS= read -r line; do
    l=$(printf '%s' "$line" | sed -n 's/.*left 0x\([0-9a-f]*\) mid 0x\([0-9a-f]*\) right 0x\([0-9a-f]*\).*/\1 \2 \3/p')
    [[ -n "$l" ]] || continue
    set -- $l
    ALLV="$ALLV $1/$2/$3"
    if [[ "$1" != "$2" ]]; then MIDNE=$((MIDNE + 1)); fi
    # R is byte 2 under BGRA; b621 settled the order and b623 relied on it.
    r=$(( (16#$1 >> 16) & 0xff ))
    if (( r != 0x40 )); then BADR=$((BADR + 1)); fi
    if [[ "$1" == "$2" && "$2" == "$3" ]]; then
        EQ=$((EQ + 1))
    else
        NE=$((NE + 1))
        [[ -n "$FIRSTNE" ]] || FIRSTNE="row $1=$2=$3"
    fi
done < <(grep -a 'b590 row ' "$L" | grep 'left 0x')

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b590 row lines       : $ROWS   ($SENT all sentinel, $ROWSV with values)"
echo "    b623 band draws      : $BAND"
echo "    wiring block ran     : $WIRE   (the state under test is b623's)"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34   (b623's one wedge event, expected)"
echo "    rows with 3 values   : $((EQ + NE))   EQUAL $EQ   DIFFERENT $NE"
echo "      left != mid (POST-HOC): $MIDNE of $((EQ + NE))   (a ramp must differ here; the right edge may not)"
echo "      R != 0x40 in       : $BADR dwords (0 means every one is kIr3FsVarCol's)"
echo "      first differing    : ${FIRSTNE:-<none>}"
echo "      values (l/m/r)     :$ALLV"
echo
echo "=== reading it ==="
echo
if ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b625. The init marker is absent and it prints"
    echo "    unconditionally, so this is not a dead boot's silence."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. Record it as a new outcome; do not explain it from this"
    echo "    build. The change was a reader, so a panic is a NEW fact."
elif (( BAND == 0 )); then
    echo "    VERDICT: no_band"
    echo "    THE BAND NEVER RAN ($BAND band draws). A null about the boot."
elif (( ROWS == 0 )); then
    echo "    VERDICT: probe_absent"
    echo "    NO b590 ROW LINES. The probe did not run, so the reader change was"
    echo "    never reached -- do not read the varying from this capture."
elif (( ROWSV == 0 )); then
    echo "    VERDICT: no_content_rows"
    echo "    EVERY SAMPLED ROW WAS SENTINEL -- the rectangle was never written,"
    echo "    so there is no value to compare. This is about the draw landing,"
    echo "    not about the varying."
elif (( BADR > 0 )); then
    echo "    VERDICT: not_varcol"
    echo "    $BADR DWORDS DO NOT CARRY R = 0x40. kIr3FsVarCol writes 0.25 into"
    echo "    r0.z and b621 settled that byte 2 is R, so these are not its"
    echo "    output and no column comparison on them means anything."
elif [[ "$(printf '%s' "$ALLV" | tr -d ' ')" == "ff400000/ff400000/ff400000" ]] && (( EQ > 0 )); then
    echo "    VERDICT: slot8_empty"
    echo "    EVERY SAMPLED ROW READS 0xff400000 AT ALL THREE COLUMNS -- the"
    echo "    value kIr3FsVarCol makes from an EMPTY l[8]."
    echo "    -> The declared slot is empty WITHOUT a declaration, and b623"
    echo "       established that WITH one the pipe wedges. So the varying"
    echo "       needs a declaration the VPC cannot survive: the gap is"
    echo "       STRUCTURAL, not a register and not an address."
elif (( NE > 0 && EQ == 0 )); then
    echo "    VERDICT: varying_ramps"
    echo "    ALL $NE ROWS WITH CONTENT DIFFER ACROSS THE ROW. The varying"
    echo "    interpolates with x, and the photograph was too coarse to show it."
    echo "    -> M6.1 is close. NEXT: a UV scale that reaches the texture's"
    echo "       split at u = 0.5 (kFsConst c0.x), then M6.2's descriptor."
elif (( NE == 0 && EQ > 0 )); then
    echo "    VERDICT: varying_flat"
    echo "    ALL $EQ ROWS WITH CONTENT READ THE SAME DWORD AT LEFT, MIDDLE AND"
    echo "    RIGHT. The varying is constant across the whole 1242-pixel band."
    echo "    b623 showed it is not constant across DRAWS (violet band has"
    echo "    B != 0, the 64-px box has B == 0), so it is per-draw state, not a"
    echo "    per-pixel coordinate -- and a wallpaper, which is an image mapped"
    echo "    across a quad, cannot be drawn from it."
    echo "    -> THE GAP IS THE INTERPOLATOR, NOT THE DESCRIPTOR. NEXT: the"
    echo "       VPC's thread assignment and mode tables (b617 is the half that"
    echo "       runs once a value exists), not another SP register."
else
    echo "    VERDICT: mixed"
    echo "    $EQ ROWS EQUAL, $NE ROWS DIFFERENT. The pre-registered test was"
    echo "    'three equal', so this boot does NOT return the flat branch -- but"
    echo "    the pattern has to be read before it is called a ramp:"
    echo "      left != mid in $MIDNE of $((EQ + NE)) rows (POST-HOC test)."
    echo "    A linear ramp across a 1242-pixel band MUST change between the left"
    echo "    edge and the middle. If that count is 0, the only difference is at"
    echo "    x = w-1 -- the quad's last column -- and this is a FLAT band with an"
    echo "    edge pixel, not a gradient. If it is non-zero, it is a real ramp."
    echo "    -> Do not spend another boot on a value argument: the next reader"
    echo "       should count DISTINCT DWORDS PER ROW. A flat row of 1242 px has"
    echo "       one; a ramp cannot. That is a count, so it needs the values"
    echo "       printed beside it -- which this build already does."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b625 SLOT-8\|b590 row \|b623 SET COMPLETE\|b623 band ' "$L" \
    | tail -10 | cut -c1-200
