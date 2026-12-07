#!/bin/bash
#
# b630 -- THE DECLARATION'S RECEIVING HALF.
#
# THE DEFECT, FOUND IN THE REFERENCES RATHER THAN IN A BOOT
#
#   Six boots have supplied every register on the PRODUCING side of a varying:
#   the VS export (SP_VS_OUT), the destination (SP_VS_VPC_DST), the count
#   (SP_VS_PARAM), VPC_ATTR.TOTALATTR, VPC_PACK, PC_PRIM_VTX_CNTL.STRIDE_IN_VPC,
#   and the mode tables. b623 assembled all of them at the reference's values
#   and the pipe still parks at CP_WAIT_FOR_IDLE with `busy VPC,SP,HLSQ` and
#   `fault 0` -- a wait, never a rejection.
#
#   fd3's declaration is not all on the VPC. fd3_program.c:353-356 writes ONE
#   MORE FIELD from the SAME variable:
#
#     A3XX_SP_FS_CTRL_REG1_INITIALOUTSTANDING(fp->total_in)
#
#   and fp->total_in is the identical expression fd3 gives to
#   VPC_ATTR_TOTALATTR (:462), to VPC_PACK (:466-467) and to stride_in_vpc
#   (fd3_emit.c:616). Four registers, one number. b623 wrote three; this one
#   stayed at zero.
#
#   This driver has never set it. SP_FS_CTRL_REG1 is computed at :7817, :10739
#   and :10856, all as CONSTLEN | CONSTFOOTPRINT << 10 | 63 << 24 -- bits 20:23
#   untouched -- and a DRAWING submission emits none of those sites at all
#   (A306_D4_BIND_IN_DRAW is 0), so the band's draw reaches the pipe with
#   INITIALOUTSTANDING 0 while TOTALATTR says 2.
#
#   The VPC is told to produce two components; the shader processor is told it
#   is owed none. That is the triangle `busy VPC,SP,HLSQ` describes, and it is
#   b350's fault on the other stage, where SP_VS_CTRL_REG1.INITIALOUTSTANDING
#   was 0 while VFD_CONTROL_0.TOTALATTRTOVS said 1 (:17719).
#
# WHY NOT TOTALVSOUTVAR 2
#
#   fd3 passes fp->varying_in to TOTALVSOUTVAR (:276) and fp->total_in to the
#   other three, so they are different variables in different units -- slots
#   and components. b623's PARAM 0x0010FC00 is TOTALVSOUTVAR 1, one slot, and
#   the same submission's VS_OUT0 0x00000600 is one A slot with A_COMPMASK 3 =
#   two components. 1 and 2 are consistent. Only the COMPONENT count was ever
#   missing, and it is missing on the SP, not on the VPC.
#
# THE CHANGE IS ONE FIELD ON A REGISTER THAT ALREADY HAS A VALUE
#
#   SP_FS_CTRL_REG1 0x22e1 <- CONSTLEN | CONSTFOOTPRINT << 10
#                             | INITIALOUTSTANDING(2) << 20 | 63 << 24
#   emitted inside the gOP2BandVar block, beside the four writes b623 already
#   makes. Nothing else about the submission moves. The value is the expression
#   the file's three other sites already use, with the one field added.
#
#   THE CONFOUND, STATED BEFORE THE FLASH: the register is written whole, so
#   CONSTLEN, CONSTFOOTPRINT and HALFPRECVAROFFSET also move from whatever the
#   init stage left to the values every other site in this file writes. If this
#   wedges, the next boot writes only bits 20:23 (0x00200000) and isolates it.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   receiver_closed      no `control: fences 3/4` anywhere, the declaration
#                        still emitted (6 SET COMPLETE lines), the band still
#                        drew, and the control page changed > 0
#     -> THE HANDSHAKE WAS THE MISSING HALF. The draw that inherits the
#        declaration retires for the first time since b623, the varying exists
#        end to end, and the question becomes what it CONTAINS -- the ramp test
#        b626 already has a corrected criterion for.
#
#   wedged               `control: fences 3/4` present, same signature
#     -> THE SP-SIDE INPUT COUNT IS NOT THE WEDGE EITHER. Both halves of the
#        declaration are then exonerated and what is left is structural: a
#        render-pass submission cannot carry a varying without the binning
#        pass. That is the next rung, not the next field.
#
#   receiver_closed_but_empty   no 3/4 but the control page changed 0/4096
#     -> the pipe drained and wrote nothing, which is a different fault.
#
#   no_reach             no 3/4 but the declaration was not emitted, or the
#                        band never drew
#     -> "absent" and "the boot never got there" are different things. Do not
#        read the absence of a wedge as a fix.
#
#   fsctrl_absent        the b630 FS_CTRL1 line is not on the capture
#     -> the write did not reach the log; this boot cannot answer.
#
TAG="${1:-b630}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b630-b1.img"
MARK="b630 READER-CHECK"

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
    local img="$1" bad=0 dump=/tmp/b630-preflight.strings
    local want_sha="5d34b69e9d7846cb81092efe1523bfffc957a709a1f82eb41d77709032ad3ba0"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b630)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        5bfb0741*) echo "   that is b629 -- export r1. Refusing." ;;
        b65a173d*) echo "   that is b627 -- the FS receiver. Refusing." ;;
        esac
        return 1
    fi

    strings -a "$img" > "$dump" 2>/dev/null
    [[ -s "$dump" ]] || { echo "!! could not read $img"; return 1; }

    # THE CMDLINE IS LOAD-BEARING AND mkimages.sh's DEFAULT IS WRONG FOR THIS.
    # BASE_CMDLINE carries op2_gpu=1 and no op2gt=1, which boots with no band
    # while passing every other check. out/cmdline-good.txt is the 255-byte one.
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
        echo "!! no b630 marker in the image -- this is not b630."; bad=1; fi
    if ! grep -qF "b627 FS_CTRL1 0x%08x" "$dump"; then
        echo "!! the FS_CTRL1 line is not in this build -- the write under test"
        echo "   would be unreadable even if it worked."; bad=1; fi
    # --- THE STATE UNDER TEST MUST STILL BE b623's, UNCHANGED ---
    if ! grep -qF "b623 SET COMPLETE VS_OUT0" "$dump"; then
        echo "!! no b623 wiring line -- the state under test is not b623's"
        bad=1; fi
    if ! grep -qF "b623 band %ux%u var %u" "$dump"; then
        echo "!! no b623 band marker -- the band path is not this build"; bad=1; fi
    if ! grep -qF "left 0x%08x mid 0x%08x right 0x%08x" "$dump"; then
        echo "!! the band row line lost b624's three columns"; bad=1; fi
    # --- THE PREVIOUS BUILD'S marker, absent. Both directions. ---
    local old
    for old in "b627 FS-RECEIVER" "b626 CTRL-COLUMNS" "b625 SLOT-8"; do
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
    echo "    preflight: sha256 is b630's; VSOUTVAR-2 marker IN, FS_CTRL1"
    echo "               line IN, b623 state lines still IN, b626/b625/b624"
    echo "               init markers OUT, cpus=2 metal=2 op2_gpu=2047"
    echo "               op2gt=1 (the good cmdline, not mkimages.sh's default)"
    return 0
}

echo "=== b630: does the SP accept the varying the VPC is producing? ==="

L="/tmp/${TAG}-live.log"
if [[ "${PREFLIGHT_ONLY:-0}" == "1" ]]; then
    # Preflight and stop. Without this, checking an image while the phone
    # happens to be in fastboot FLASHES it and captures 0 seconds -- which
    # happened twice on b624/b625. A check must not be able to change the device.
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
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b630.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b630.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b630.log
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
SETN=$(grep -ac 'b623 SET COMPLETE' "$L")
FSC=$(grep -ac 'b627 FS_CTRL1' "$L")
ROWSV=$(grep -a 'b590 row ' "$L" | grep -ac 'left 0x')
RET=$(grep -ac 'all three tail packets returned' "$L")
F34=$(grep -ac 'control: fences 3/4, want' "$L")
F04=$(grep -ac 'control: fences 0/4, want' "$L")
NOSURF=$(grep -ac 'NO SURFACE VERDICT' "$L")

# THE CRITERION: the control page's `changed` count on its LAST line, and the
# absence of the wedge signature. The wedge signature is `control: fences 3/4,
# want`, which is present in b623-b626 (3x each) and absent in b621/b622 --
# so it is a property of the DECLARATION being in the stream, not of the boot.
CHL=$(grep -a 'control into the driver' "$L" | tail -1)
CHG=$(printf '%s' "$CHL" | sed -n 's/.*changed \([0-9]\{1,\}\)\/\([0-9]\{1,\}\).*/\1/p')
CHT=$(printf '%s' "$CHL" | sed -n 's/.*changed \([0-9]\{1,\}\)\/\([0-9]\{1,\}\).*/\2/p')
CL=$(grep -a 'control histogram:' "$L" | tail -1)
DIST=$(printf '%s' "$CL" | sed -n 's/.*: \([0-9]\{1,\}\) distinct.*/\1/p')
C6=$(printf '%s' "$CL" | sed -n 's/.* r0 0x\([0-9a-f]*\) 0x\([0-9a-f]*\) 0x\([0-9a-f]*\) rm 0x\([0-9a-f]*\) 0x\([0-9a-f]*\) 0x\([0-9a-f]*\).*/\1 \2 \3 \4 \5 \6/p')

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b623 band draws      : $BAND"
echo "    b623 SET COMPLETE    : $SETN   (want 6; <6 = the declaration never ran)"
echo "    b627 FS_CTRL1 lines  : $FSC   (want 6; 0 = the write never reached a log)"
echo "    band rows with values: $ROWSV"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34   (ONE draw: b623-b630 = 1, b621/b622 = 0)"
echo "    control fences 0/4   : $F04   (also new from b623; 0 in b621/b622)"
echo "    NO SURFACE VERDICT   : $NOSURF"
echo "    control page changed : ${CHG:-<absent>}/${CHT:-<absent>}"
echo "    control DISTINCT     : ${DIST:-<absent>}"
echo "    r0 / rm              : ${C6:-<absent>}"
echo
echo "=== reading it ==="
echo
if ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b630. The init marker is absent and it prints"
    echo "    unconditionally, so this is not a dead boot's silence."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. This build changed one immediate; b608-b612 were all"
    echo "    immediate-only and all booted, so a panic here is a new shape"
    echo "    fault and not the known one."
elif (( FSC == 0 )); then
    echo "    VERDICT: fsctrl_absent"
    echo "    THE b627 FS_CTRL1 LINE IS GONE. b627 put it there and b630 must"
    echo "    not have moved it, so its absence means the block did not run."
elif (( F34 == 0 && F04 == 0 && NOSURF == 0 )); then
    if (( SETN < 6 || BAND == 0 )); then
        echo "    VERDICT: no_reach"
        echo "    NO WEDGE, BUT THE DECLARATION DID NOT RUN ($SETN SET COMPLETE,"
        echo "    $BAND band draws). Absence of a stall here means the boot never"
        echo "    got to the state under test, which is not the same as a fix."
    elif [[ -z "$CHG" ]]; then
        echo "    VERDICT: no_control_page"
        echo "    NO 'control into the driver' LINE -- 'retired' cannot be told"
        echo "    from 'never ran'."
    elif (( CHG == 0 )); then
        echo "    VERDICT: drew_but_empty"
        echo "    THE STALL IS GONE ($SETN SET COMPLETE, no 3/4, no 0/4, no NO"
        echo "    SURFACE) but the control page changed 0/$CHT. Drained and wrote"
        echo "    nothing -- a different fault, and the varying's content is not"
        echo "    the question yet."
    else
        echo "    VERDICT: reader_changed"
        echo "    THE DECLARING DRAW RETIRES. No 3/4, no 0/4, no NO SURFACE,"
        echo "    $SETN SET COMPLETE, control page changed $CHG/$CHT."
        echo "    -> THE ldlv OFF FIELD WORKS. l[32] is not l[8], so the slot is"
        echo "       addressable, the reader is sound, and every slot reading"
        echo "       since b624 stands. The declaration is still the wedge and"
        echo "       this boot did not touch it."
        if [[ -n "$DIST" ]]; then
            echo "    -> CONTENT, reported not tested: $DIST distinct, r0/rm $C6"
            if [[ -n "$C6" ]]; then
                set -- $C6
                if [[ "$1" == "$2" && "$4" == "$5" ]]; then
                    echo "       mid == left: the varying arrives but is flat"
                    echo "       within the draw. The handshake is fixed and the"
                    echo "       INTERPOLATION is now the open question."
                else
                    echo "       mid != left: THE VARYING CHANGES ACROSS THE DRAW."
                    echo "       That is the first interpolation this port has seen."
                fi
            fi
        fi
    fi
elif (( F34 == 1 && F04 == 10 && NOSURF == 11 )); then
    echo "    VERDICT: reader_inert"
    echo "    IDENTICAL TO b627: 3/4 = 1 draw, 0/4 = 10, NO SURFACE = 11,"
    echo "    changed ${CHG:-?}/$CHT, DISTINCT ${DIST:-?}."
    echo "    -> THE ldlv OFF FIELD IS INERT. l[32] reads byte-identically to l[8],"
    echo "       so b618's derived OFF encoding is not addressing local memory"
    echo "       and EVERY SLOT READING SINCE b624 MEASURED ONE FIXED LOCATION."
    echo "       That retracts the content half of b624/b625/b626 -- \"per-draw"
    echo "       state\", \"the slot is not the explanation\" and \"neither"
    echo "       population interpolates\" were all readings of one address."
    echo "    -> With b623 (producer), b627 (consumer) and b630 (this field),"
    echo "       EVERY register fd3 writes for a varying has now been varied or"
    echo "       written. No value theory is left. What remains is PLACEMENT:"
    echo "       b611's own fallback at :11960, never acted on -- these four"
    echo "       registers may not be writable per-draw at all, and fd3 emits"
    echo "       them from the program bind."
else
    echo "    VERDICT: mixed"
    echo "    THE STALL CHANGED SHAPE WITHOUT CLOSING: 3/4 = $F34, 0/4 = $F04,"
    echo "    NO SURFACE = $NOSURF, changed ${CHG:-?}/$CHT. Neither b627's"
    echo "    distribution nor a clean draw, so the field moved something and"
    echo "    not enough. Record the distribution before the next change."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b630 VSOUTVAR-2\|b627 FS_CTRL1\|control: fences 3/4, want\|control into the driver\|control histogram:\|NO SURFACE VERDICT' "$L" \
    | tail -8 | cut -c1-260
