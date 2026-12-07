#!/bin/bash
#
# b627 -- THE DECLARATION'S RECEIVING HALF.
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
#   fsctrl_absent        the b627 FS_CTRL1 line is not on the capture
#     -> the write did not reach the log; this boot cannot answer.
#
TAG="${1:-b627}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b627-b1.img"
MARK="b627 FS-RECEIVER"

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
    local img="$1" bad=0 dump=/tmp/b627-preflight.strings
    local want_sha="b65a173d47da09b39fa8167dd1ff210e725a80d544a3d43bc123750a48ba02d5"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b627)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        e8b20302*) echo "   that is b626 -- control columns. Refusing." ;;
        955d290b*) echo "   that is b625 -- l[8], no columns. Refusing." ;;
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
        echo "!! no b627 marker in the image -- this is not b627."; bad=1; fi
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
    for old in "b626 CTRL-COLUMNS" "b625 SLOT-8" "b624 COLUMN-PROBE"; do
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
    echo "    preflight: sha256 is b627's; FS-RECEIVER marker IN, FS_CTRL1"
    echo "               line IN, b623 state lines still IN, b626/b625/b624"
    echo "               init markers OUT, cpus=2 metal=2 op2_gpu=2047"
    echo "               op2gt=1 (the good cmdline, not mkimages.sh's default)"
    return 0
}

echo "=== b627: does the SP accept the varying the VPC is producing? ==="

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
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b627.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b627.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b627.log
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
echo "    control fences 3/4   : $F34   (ONE draw: b623-b627 = 1, b621/b622 = 0)"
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
    echo "    THE IMAGE WAS NOT b627. The init marker is absent and it prints"
    echo "    unconditionally, so this is not a dead boot's silence."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. b605 added the same number of statements to this block"
    echo "    and booted, so this would be a NEW shape fault, not the known one."
elif (( FSC == 0 )); then
    echo "    VERDICT: fsctrl_absent"
    echo "    THE b627 FS_CTRL1 LINE IS NOT ON THE CAPTURE. Either the write did"
    echo "    not execute or the log was cut before it. This boot cannot answer"
    echo "    whether the SP accepts the varying; do not read the 3/4 below."
elif (( F34 > 0 )); then
    echo "    VERDICT: wedged"
    echo "    THE INHERITING DRAW STILL PARKS: $F34 draw at fences 3/4, $F04 at"
    echo "    0/4, $NOSURF NO SURFACE VERDICT, control page changed ${CHG:-?}/$CHT."
    echo "    BASELINE FOR 'SAME': b626 reads 3/4 = 1, 0/4 = 10, NO SURFACE = 11,"
    echo "    DISTINCT = 4. A count is a count of LINES; one draw prints three of"
    echo "    them (the ', want' line, the 'rbbm' line, and the 'into the"
    echo "    driver' line), so 3/4 = 1 draw and never 3."
    if (( F04 == 10 && NOSURF == 11 )); then
        echo "    -> THIS IS A NULL, NOT A NEW FAULT: every measured number equals"
        echo "       b626's. The write was EMITTED ($FSC lines, 0x3f201404) and"
        echo "       changed nothing observable."
    fi
    echo "    -> THE SP-SIDE INPUT COUNT IS NOT THE WEDGE EITHER. INITIALOUTSTANDING"
    echo "       is now written and the pipe still waits with the same signature,"
    echo "       so BOTH halves of the declaration are exonerated: the producer's"
    echo "       four registers (b623) and the consumer's count (b627)."
    echo "    -> CAVEAT, and it is not small: this NULL is on a write with no"
    echo "       readback. A packet length proves the write ran; it does not prove"
    echo "       the field was read. A readback of 0x22e1 is available from"
    echo "       stateProbe()'s fGPU and is not available from this stream"
    echo "       builder, so 'inert' and 'not the wedge' are still both open."
    echo "    -> NEXT IS NOT THE BINNING PASS: §7.156 already falsified that"
    echo "       (use_hw_binning() is false at nbins <= 2 and fd3 renders varyings"
    echo "       there). The untested candidate is b611's own fallback -- that"
    echo "       these registers cannot be written PER-DRAW at all, and fd3 emits"
    echo "       them from the program bind instead."
elif (( SETN < 6 || BAND == 0 )); then
    echo "    VERDICT: no_reach"
    echo "    NO WEDGE, BUT THE DECLARATION DID NOT RUN ($SETN SET COMPLETE,"
    echo "    $BAND band draws). Absence of a wedge here means the boot never"
    echo "    got to the state under test, which is not the same as a fix."
elif [[ -z "$CHG" ]]; then
    echo "    VERDICT: no_control_page"
    echo "    NO 'control into the driver' LINE -- the control draw never"
    echo "    reported, so 'retired' cannot be told from 'never ran'."
elif (( CHG == 0 )); then
    echo "    VERDICT: receiver_closed_but_empty"
    echo "    NO WEDGE AND THE DECLARATION RAN, but the control page changed"
    echo "    0/$CHT -- the pipe drained and wrote nothing. That is a different"
    echo "    fault from a wait, and the varying's CONTENT is not the question yet."
else
    echo "    VERDICT: receiver_closed"
    echo "    NO WEDGE ($F34 fences 3/4), THE DECLARATION RAN ($SETN SET"
    echo "    COMPLETE), and the control page changed $CHG/$CHT."
    echo "    -> THE HANDSHAKE WAS THE MISSING HALF. INITIALOUTSTANDING is the"
    echo "       field: the VPC produced two components and the SP now accepts"
    echo "       them. This is the first draw to inherit the declaration and"
    echo "       retire since b623."
    if [[ -n "$DIST" ]]; then
        echo "    -> CONTENT, reported not tested: $DIST distinct, r0/rm $C6"
        if [[ -n "$C6" ]]; then
            set -- $C6
            if [[ "$1" == "$2" && "$4" == "$5" ]]; then
                echo "       mid == left in both rows: the varying ARRIVES but is"
                echo "       still flat within the draw. The ramp question is now"
                echo "       about the BAND's own draw, not about the handshake."
            else
                echo "       mid != left: the varying CHANGES ACROSS THE DRAW."
                echo "       That is the first interpolation this port has seen."
            fi
        fi
    fi
    echo "    -> NEXT: the band probe's per-row COUNT of the odd dword, which"
    echo "       separates DITHER (~15 in every row) from a STEP (64 in some"
    echo "       rows, 0 in others)."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b627 FS-RECEIVER\|b627 FS_CTRL1\|control: fences 3/4, want\|control into the driver\|control histogram:\|NO SURFACE VERDICT' "$L" \
    | tail -8 | cut -c1-260
