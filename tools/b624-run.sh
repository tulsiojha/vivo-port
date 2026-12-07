#!/bin/bash
#
# b624 -- IS THE VARYING FLAT WITHIN A DRAW, OR DOES IT RAMP?
#
# THE QUESTION b623 LEFT OPEN, AND WHY IT MATTERS MORE THAN THE NEXT REGISTER
#
#   b623 proved three things: the complete varying set still wedges the pipe
#   (the declaration is what stalls), l[0] is NOT zero without a declaration,
#   and the band it drew is violet on layer A and green on layer B. The panel
#   showed NO horizontal gradient, but the panel witnesses presence, order and
#   extent -- a level claim cannot come from a photograph.
#
#   So the open question is spatial and cheap: is the dword at the left edge of
#   a row the same as the dword at its middle and its right edge?
#
#     three equal numbers   the varying is FLAT within the draw -- one value
#                           for the whole 1242-pixel band. That value may still
#                           be geometry-dependent (b623: violet band has B != 0,
#                           the 64-px box has B == 0), so it is per-draw state,
#                           not a per-pixel coordinate. A wallpaper is an image
#                           mapped across a quad and CANNOT be drawn from it.
#                           The gap is then the INTERPOLATOR (VPC), not the
#                           descriptor and not another state register.
#
#     three different ones  the varying DOES vary with x and the photograph was
#                           too coarse. M6.1 is close: the next step is the UV
#                           scale (a walk that reaches the texture's split),
#                           then M6.2's descriptor.
#
# THE CHANGE IS A READER AND NOTHING ELSE
#
#   The band probe (b590) already samples OP2_FB_BAND_ROWS_N rows of the
#   rectangle and prints a bucket count per row. It printed no VALUE, so a row
#   of one colour and a row of another printed the same three counts -- the
#   b541 blindness one level down. b624 adds the dword at x=0, x=w/2 and x=w-1
#   to that line. The draw, the program, the geometry, the state and the call
#   count are b623's, so the b603-b613 shape rule is untouched and this boot
#   cannot panic for the reason those did.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   FLAT   every content row reads left == mid == right
#     -> the varying is constant within a draw. M6.1's blocker is the VPC's
#        interpolation, and the next rung is its thread assignment / mode
#        tables (b617 is the half that runs once a value exists).
#
#   RAMP   at least one content row reads left != mid != right
#     -> the varying interpolates and the panel was too coarse. M6.1 is close;
#        next is a UV scale that reaches the texture's split at u = 0.5.
#
#   MIXED  some rows equal, some not
#     -> record it. Do not explain it from this build: a partial ramp is a new
#        fact and the population that produced it has to be named first.
#
#   R is 0x40 in every dword under BGRA (b621 settled the order), so a row whose
#   R is not 0x40 is not kIr3FsVarCol's output and the verdict says so instead
#   of reading a colour off it.
#
TAG="${1:-b624}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b624-b1.img"
MARK="b624 COLUMN-PROBE"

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
    local img="$1" bad=0 dump=/tmp/b624-preflight.strings
    local want_sha="21b278d107c20dc9bd1fb5bdbe86a45ea98b7969b803dbb5edee7bad778b4cf1"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b624)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        7f43fbda*) echo "   that is b623 -- the complete varying set. Refusing." ;;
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
        echo "!! no b624 marker in the image -- this is not b624."; bad=1; fi
    if ! grep -qF "left 0x%08x mid 0x%08x right 0x%08x" "$dump"; then
        echo "!! the row line does not carry the three columns -- the reader"
        echo "   change is not in this build, so the boot would answer nothing."
        bad=1; fi
    # The band path and the varying state must still be b623's, or this is a
    # different experiment wearing b624's name.
    if ! grep -qF "b623 band %ux%u var %u" "$dump"; then
        echo "!! no b623 band marker -- the band path is not this build"; bad=1; fi
    if ! grep -qF "b623 SET COMPLETE VS_OUT0" "$dump"; then
        echo "!! no b623 wiring line -- the state under test is not b623's"
        bad=1; fi
    # --- THE PREVIOUS BUILD'S marker, absent. Both directions. ---
    if grep -qF "b623 SET-COMPLETE" "$dump"; then
        echo "!! carries b623's init marker -- the init line was not replaced,"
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
    echo "    preflight: sha256 is b624's; COLUMN-PROBE marker IN, three-column"
    echo "               row line IN, b623 state lines still IN, b623 init marker"
    echo "               OUT, probe write UNREACHABLE, F5 payload = DECLARED,"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b624: is the varying flat within a draw, or does it ramp? ==="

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
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b624.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b624.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b624.log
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
    echo "    THE IMAGE WAS NOT b624. The init marker is absent and it prints"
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
grep -a 'b624 COLUMN-PROBE\|b590 row \|b623 SET COMPLETE\|b623 band ' "$L" \
    | tail -10 | cut -c1-200
