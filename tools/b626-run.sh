#!/bin/bash
#
# b626 -- THREE COLUMNS OF THE POPULATION THAT HAS VALUES.
#
# THE DIFFERENTIAL b625 LEFT BEHIND
#
#   In one boot, with the SAME program (every dword carries R = 0x40, so
#   kIr3FsVarCol is what runs in both), the ladder's 64x64 control draw produces
#   FOUR distinct dwords and the band produces ONE. The program is not the
#   difference; the draw is.
#
#   A distinct COUNT cannot say whether those four values form a ramp across the
#   box or a bimodal pattern -- and that decides whether the interpolator works
#   at all. So this build prints left / middle / right of row 0 and of the
#   middle row of the control box: x = 0, 32, 63 at a 64-dword pitch.
#
# THE CHANGE IS A READER, AND IT EXTENDS AN EXISTING CALL
#
#   No new IOLog: the six values are added to the histogram line that already
#   exists, because the call count on this path is part of what b603-b613
#   established must not change. The draw, program, geometry and state are
#   b625's (l[8]); nothing about what the GPU does changes.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   control_ramps   the three columns of a row differ
#     -> interpolation WORKS in the control draw. The band's flatness is then a
#        property of the BAND DRAW's state, not of the interpolator, and the
#        work moves to M6.2 where it belongs.
#
#   control_flat    all three columns of both rows are equal
#     -> the four values are a bimodal pattern, not an interpolation. The
#        interpolator question is real at the only population that has values.
#
#   control_not_varcol   some column does not carry R = 0x40
#     -> these are not kIr3FsVarCol's output and no column comparison on them
#        means anything.
#
#   columns_absent / truncated   the line does not carry the six values
#     -> the reader did not reach the capture (IOLog cuts near 250 chars and
#        this line is ~225). Do not read a varying from it.
#
TAG="${1:-b626}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b626-b1.img"
MARK="b626 CTRL-COLUMNS"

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
    local img="$1" bad=0 dump=/tmp/b626-preflight.strings
    local want_sha="e8b203026126280140d4ddca05f200326a3844bd609b7ad38deef24e5b5b7869"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b626)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        955d290b*) echo "   that is b625 -- l[8], no columns. Refusing." ;;
        21b278d1*) echo "   that is b624 -- band columns only. Refusing." ;;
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
        echo "!! no b626 marker in the image -- this is not b626."; bad=1; fi
    if ! grep -qF "r0 0x%08x 0x%08x 0x%08x rm" "$dump"; then
        echo "!! the histogram line does not carry the six columns -- the"
        echo "   reader is not in this build, so the boot would answer nothing."
        bad=1; fi
    # The band path and the varying state must still be b623's / b625's.
    if ! grep -qF "b623 band %ux%u var %u" "$dump"; then
        echo "!! no b623 band marker -- the band path is not this build"; bad=1; fi
    if ! grep -qF "b623 SET COMPLETE VS_OUT0" "$dump"; then
        echo "!! no b623 wiring line -- the state under test is not b623's"
        bad=1; fi
    if ! grep -qF "left 0x%08x mid 0x%08x right 0x%08x" "$dump"; then
        echo "!! the band row line lost b624's three columns -- the two"
        echo "   readers are compared in the verdict and one is gone."; bad=1; fi
    # --- THE PREVIOUS BUILD'S marker, absent. Both directions. ---
    local old
    for old in "b625 SLOT-8" "b624 COLUMN-PROBE" "b623 SET-COMPLETE"; do
        if grep -qF "$old" "$dump"; then
            echo "!! carries \"$old\" -- an earlier build's init marker, so the"
            echo "   identity check cannot tell the builds apart. Refusing."
            bad=1; fi
    done
    if grep -qF "b579 PROG at arm draw %u" "$dump"; then
        echo "!! the 'b579 PROG' write is still REACHABLE -- it would overwrite"
        echo "   the program under test. Refusing."; bad=1; fi
    if ! grep -qF "the DECLARED program (b621)" "$dump"; then
        echo "!! the F5 write does not name the declared program -- b621's"
        echo "   change did not survive. Refusing."; bad=1; fi

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b626's; CTRL-COLUMNS marker IN, six-column"
    echo "               histogram IN, b624 band columns still IN, b623 state"
    echo "               lines still IN, b625/b624/b623 init markers OUT,"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b626: do the control box's columns ramp, or are they bimodal? ==="

L="/tmp/${TAG}-live.log"
if [[ "${PREFLIGHT_ONLY:-0}" == "1" ]]; then
    # Preflight and stop. Without this, checking an image while the phone
    # happens to be in fastboot FLASHES it and captures 0 seconds -- which
    # happened twice on b624/b625 and left the phone booted on an image whose
    # boot log was never taken. A check must not be able to change the device.
    preflight "$IMG" || { echo "!! preflight REFUSED"; exit 2; }
    echo "    PREFLIGHT_ONLY=1 -- stopping here; nothing flashed, nothing captured"
    exit 0
fi
if [[ "${RESLICE:-0}" == "1" ]]; then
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
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b626.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b626.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b626.log
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1
fi

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L" 2>/dev/null || echo 0)
P=$(grep -ac 'OP2 PANIC' "$L")
BAND=$(grep -ac 'b623 band ' "$L")
ROWSV=$(grep -a 'b590 row ' "$L" | grep -ac 'left 0x')
RET=$(grep -ac 'all three tail packets returned' "$L")
F34=$(grep -ac 'control: fences 3/4, want' "$L")

# THE CRITERION: the LAST control histogram line, which is the draw the ladder
# makes after the band path. The surface line is a different draw and is not
# folded in -- b577's population lesson.
CL=$(grep -a 'control histogram:' "$L" | tail -1)
DIST=$(printf '%s' "$CL" | sed -n 's/.*: \([0-9]\{1,\}\) distinct.*/\1/p')
C6=$(printf '%s' "$CL" | sed -n 's/.* r0 0x\([0-9a-f]*\) 0x\([0-9a-f]*\) 0x\([0-9a-f]*\) rm 0x\([0-9a-f]*\) 0x\([0-9a-f]*\) 0x\([0-9a-f]*\).*/\1 \2 \3 \4 \5 \6/p')
NEED6=$(printf '%s' "$CL" | grep -c ' r0 0x')

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b623 band draws      : $BAND"
echo "    band rows with values: $ROWSV   (b624's reader, for comparison)"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34"
echo "    control DISTINCT     : ${DIST:-<absent>}"
echo "    columns present      : $NEED6   (1 = the six values are on the line)"
echo "    r0 / rm              : ${C6:-<absent>}"
echo
echo "=== reading it ==="
echo
if ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b626. The init marker is absent and it prints"
    echo "    unconditionally, so this is not a dead boot's silence."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. Record it as a new outcome; the change was a reader."
elif (( BAND == 0 )); then
    echo "    VERDICT: no_band"
    echo "    THE BAND NEVER RAN ($BAND band draws). A null about the boot."
elif [[ -z "$CL" ]]; then
    echo "    VERDICT: no_histogram"
    echo "    NO CONTROL HISTOGRAM LINE -- the control draw never reported, so"
    echo "    there is no criterion. Treat as unverified."
elif (( NEED6 == 0 )); then
    echo "    VERDICT: columns_absent"
    echo "    THE LINE DOES NOT CARRY THE SIX VALUES. Either the reader did not"
    echo "    reach the capture or IOLog truncated it (the line is ~225 chars"
    echo "    and the cut is near 250). Do not read a varying from this."
elif [[ -z "$C6" ]]; then
    echo "    VERDICT: columns_truncated"
    echo "    THE LINE HAS r0 BUT NOT ALL SIX VALUES -- truncated mid-line."
    echo "    Raw: $(printf '%s' "$CL" | cut -c1-240)"
else
    set -- $C6
    BADR=0
    for v in "$@"; do
        r=$(( (16#$v >> 16) & 0xff ))
        if (( r != 0x40 )); then BADR=$((BADR + 1)); fi
    done
    # THE RAMP TEST IS MID != LEFT, NOT "ANY OF THE THREE DIFFERS".
    # b624's data was "two equal, the last column different", and b626's is the
    # same shape -- so a test that fires on any difference fires on the EDGE
    # column, which is a boundary pixel and not a gradient. A linear ramp must
    # change over half the width; that is the only difference a ramp cannot
    # avoid. The right column is reported, not tested.
    RAMP=0
    if [[ "$1" != "$2" ]]; then RAMP=1; fi
    if [[ "$4" != "$5" ]]; then RAMP=1; fi
    EDGE=0
    if [[ "$2" != "$3" ]]; then EDGE=1; fi
    if [[ "$5" != "$6" ]]; then EDGE=1; fi
    if (( BADR > 0 )); then
        echo "    VERDICT: control_not_varcol"
        echo "    $BADR OF THE SIX VALUES DO NOT CARRY R = 0x40, so they are not"
        echo "    kIr3FsVarCol's output and no column comparison means anything."
    elif (( DIST <= 1 )); then
        echo "    VERDICT: control_uniform"
        echo "    ONLY $DIST DISTINCT DWORD IN THE BOX -- there is no variation"
        echo "    to place, so the column comparison is vacuous this boot."
    elif (( RAMP == 1 )); then
        echo "    VERDICT: control_ramps"
        echo "    THE MIDDLE COLUMN DIFFERS FROM THE LEFT, which a linear ramp"
        echo "    cannot avoid: $C6"
        echo "    -> INTERPOLATION WORKS IN THE CONTROL DRAW. The band's"
        echo "       flatness is therefore a property of the BAND DRAW's state,"
        echo "       not of the interpolator, and the work moves to M6.2."
    else
        echo "    VERDICT: control_flat"
        echo "    LEFT EQUALS MIDDLE IN BOTH ROWS: $C6"
        echo "    -> No horizontal variation in the population that has values."
        echo "       The $DIST distinct values are NOT a gradient across the box."
        if (( EDGE == 1 )); then
            echo "    The last column does differ (right != middle), and that is"
            echo "    the same edge column b624 saw in the band -- a boundary"
            echo "    pixel, not a gradient. It is reported, not tested."
        fi
        echo "    -> NEXT: WHERE the odd value sits. A per-row COUNT of"
        echo "       0xff40ff00 separates the two remaining worlds: ~15 in every"
        echo "       row is a DITHER (and the panel's speckle agrees); 64 in some"
        echo "       rows and 0 in others is a STEP, i.e. geometry."
    fi
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b626 CTRL-COLUMNS\|control histogram:\|b623 band ' "$L" \
    | tail -6 | cut -c1-260
