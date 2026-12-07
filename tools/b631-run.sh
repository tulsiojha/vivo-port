#!/bin/bash
#
# b631 -- THE VARYING STATE MOVES TO WHERE THE REFERENCE PUTS IT.
#
# WHY THIS AND NOT A SIXTH VALUE
#
#   Five nulls have now changed a VALUE on a complete declaration: b623 (the
#   producer set), b627 (SP_FS_CTRL_REG1.INITIALOUTSTANDING), b628
#   (TOTALVSOUTVAR 2), b629 (SP_VS_OUT[0].A_REGID 4), b630 (ldlv OFF 32). All
#   byte-identical. The surviving invariant is BINARY: every build that
#   declares ANY varying hangs, every build that declares none draws. A binary
#   cannot be fixed by a value -- which is the shape of an ORDER fault, because
#   a zero TOTALATTR makes the stride irrelevant and hides the difference.
#
# THE DEFECT, FOUND IN THE REFERENCES AT ZERO BOOT COST
#
#   The VPC block sat ~700 dwords BEFORE PC_PRIM_VTX_CNTL, and the comment
#   that put it there cited fd3_program.c:413. Line 413 is a blank line inside
#   the interpolation-mode loop. The real emit is :461-467, inside
#   fd3_program_emit, and fd3_emit.c:704 calls fd3_program_emit AFTER the
#   PC_PRIM_VTX_CNTL write at :628. The reference's order is
#
#     PC_PRIM_VTX_CNTL (STRIDE_IN_VPC)    fd3_emit.c:628
#     SP_VS_CTRL_REG1 / SP_VS_OUT         fd3_program.c:276-319
#     SP_FS_CTRL_REG1                     fd3_program.c:353-356
#     VPC_ATTR / PACK / INTERP / PS_REPL  fd3_program.c:461-479
#     the shaders, then the draw
#
#   so this driver told the VPC to produce two attributes before it told the
#   VPC the stride they are laid out with. A VPC sizing an attribute run from
#   a stride it has not been given has nothing to hand the SP; the SP waits
#   for it. `busy VPC,SP,HLSQ`, `fault 0`, parked at CP_WAIT_FOR_IDLE.
#
# THE SET IS COMPLETE -- THIS IS NOT A MISSING REGISTER
#
#   Every register fd3_program_emit writes is written by this driver (the only
#   absent one is VFD_PERFCOUNTER0_SELECT, where fd3 writes 0). The values are
#   the reference's: THRDASSIGN(1) = bit 12, LMSIZE(1) = bit 28, VPC_PACK is
#   total_in in both fields, STRIDE_IN_VPC is align(2,4)/4 = 1 floored to
#   MAX2(...,2) = 2, and 0x242 carries exactly bit 1.
#
# THE CHANGE
#
#   One call, moved. The call count, the register set and every value are
#   b630's; only the position in the submission is different. b603/b606/b607
#   (code added) and b613 (calls removed) panicked, so the shape is preserved
#   deliberately: the array and its single emit move together, still inside a
#   bare scope, still executed by every draw.
#
#   THE ORDER WITNESS. The claim under test is a claim about POSITION, so the
#   capture has to carry a position. Both writes now log their ring offset --
#   `PC_PRIM_VTX_CNTL=0x... at w=%u` and `b631 VPC BLOCK at w=%u` -- and the
#   VPC offset must be the LARGER. A boot that shows the old order did not run
#   this change and its fences are not evidence about the hypothesis. That is
#   the order_not_run verdict below.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   order_fixed          no wedge, band present, control page changed > 0
#     -> the VPC sizes its attribute run at VPC_ATTR time from the stride it
#        holds, so TOTALATTR must follow STRIDE_IN_VPC. M6.1's varying exists
#        end to end and the next question is its CONTENT, not its existence.
#
#   wedged_identically   3/4 = 1, 0/4 = 10, NO SURFACE = 11, same changed
#     -> order is not the axis. The varying path is then complete, at the
#        reference's values, in the reference's order, and still deadlocks;
#        what remains is STRUCTURAL -- the binning pass, or varying storage
#        this driver has never allocated -- and no further register will move
#        it. That closes the register axis of M6.1 by exhaustion, not by
#        preference.
#
#   drew_but_empty       no wedge but the control page changed 0
#     -> the pipe drained and wrote nothing, which is a different fault and
#        says nothing about the varying's content.
#
#   order_not_run        the witness shows the VPC block at a LOWER offset
#                        than PRIMVTX, or either line is absent
#     -> the relocation did not reach the stream. Refuse: a stall here would
#        be b630's stall and reporting it as b631's would be a lie.
#
#   panicked             PANIC present
#     -> the move changed the compiled shape after all. Re-do it as a gate.
#
#   no_reach             no wedge but the declaration never ran (<6 SET
#                        COMPLETE or 0 band draws)
#     -> "absent" is not "fixed". Do not read the absence of a stall as one.
#
TAG="${1:-b631}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b631-b1.img"
MARK="b631 VPC-ORDER"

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
    local img="$1" bad=0 dump=/tmp/b631-preflight.strings
    local want_sha="07c9ecd9772974abef1ebff48404fe8521227cd5becee3f2002223e0e5f16a3e"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b631)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        5d34b69e*) echo "   that is b630 -- ldlv OFF 32. Refusing." ;;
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

    # --- THIS BUILD'S markers, present. The order witness is the point: if the
    #     two offsets are not printed, the claim under test is unreadable. ---
    if ! grep -qF "$MARK" "$dump"; then
        echo "!! no b631 marker in the image -- this is not b631."; bad=1; fi
    if ! grep -qF "b631 VPC BLOCK at w=%u" "$dump"; then
        echo "!! the VPC block does not print its offset -- the ORDER WITNESS"
        echo "   is half missing and a stall could not be told from a no-op."
        bad=1; fi
    if ! grep -qF "PC_PRIM_VTX_CNTL=0x%08x at w=%u" "$dump"; then
        echo "!! PRIMVTX does not print its offset -- the ORDER WITNESS is the"
        echo "   other half missing."; bad=1; fi
    # --- THE STATE UNDER TEST MUST STILL BE b630's, UNCHANGED ---
    if ! grep -qF "b623 SET COMPLETE VS_OUT0" "$dump"; then
        echo "!! no b623 wiring line -- the state under test is not b623's"
        bad=1; fi
    if ! grep -qF "b627 FS_CTRL1 0x%08x" "$dump"; then
        echo "!! the FS_CTRL1 line is gone -- b627's receiver write did not"
        echo "   survive the move."; bad=1; fi
    if ! grep -qF "b623 band %ux%u var %u" "$dump"; then
        echo "!! no b623 band marker -- the band path is not this build"; bad=1; fi
    if ! grep -qF "left 0x%08x mid 0x%08x right 0x%08x" "$dump"; then
        echo "!! the band row line lost b624's three columns"; bad=1; fi
    # --- THE PREVIOUS BUILDS' DISTINCTIVE markers, absent. Both directions. ---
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
    echo "    preflight: sha256 is b631's; VPC-ORDER marker IN, both order"
    echo "               witness formats IN, b623/b627 state lines IN, b626/"
    echo "               b625/b624 init markers OUT, cpus=2 metal=2"
    echo "               op2_gpu=2047 op2gt=1 (the good cmdline)"
    return 0
}

echo "=== b631: does the VPC need the stride before the total? ==="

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
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b631.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b631.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b631.log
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
VPCN=$(grep -ac 'b631 VPC BLOCK at w=' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
F34=$(grep -ac 'control: fences 3/4, want' "$L")
F04=$(grep -ac 'control: fences 0/4, want' "$L")
NOSURF=$(grep -ac 'NO SURFACE VERDICT' "$L")

# --- THE ORDER WITNESS. The last of each: both are emitted inside one
#     submission, so the last pair belongs to the same stream. ---
WPV=$(grep -a 'PC_PRIM_VTX_CNTL=0x[0-9a-f]* at w=' "$L" | tail -1 \
      | sed -n 's/.*at w=\([0-9]\{1,\}\).*/\1/p')
WVPC=$(grep -a 'b631 VPC BLOCK at w=' "$L" | tail -1 \
      | sed -n 's/.*at w=\([0-9]\{1,\}\).*/\1/p')
ORDER="unknown"
if [[ -n "$WPV" && -n "$WVPC" ]]; then
    if (( WVPC > WPV )); then ORDER="new"; else ORDER="OLD"; fi
fi

# THE CRITERION: the control page's `changed` count on its LAST line, and the
# absence of the wedge signature. The wedge signature is `control: fences 3/4,
# want`, present in b623-b630 (once each -- one stalled draw prints three lines,
# only the `, want` form is the event) and absent in b621/b622.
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
echo "    b631 VPC block lines : $VPCN"
echo "    PRIMVTX at w         : ${WPV:-<absent>}"
echo "    VPC block at w       : ${WVPC:-<absent>}   order: $ORDER"
echo "    band rows with values: $(grep -a 'b590 row ' "$L" | grep -ac 'left 0x')"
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
    echo "    THE IMAGE WAS NOT b631. The init marker is absent and it prints"
    echo "    unconditionally, so this is not a dead boot's silence."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. b603/b606/b607 added code and b613 removed calls; both"
    echo "    shapes panicked. This build only MOVED one call, so a panic here"
    echo "    says the move changed the compiled shape anyway -- re-do it as a"
    echo "    gate rather than a relocation."
elif [[ "$ORDER" != "new" ]]; then
    echo "    VERDICT: order_not_run"
    echo "    THE ORDER WITNESS FAILED: PRIMVTX at w=${WPV:-<absent>}, VPC block"
    echo "    at w=${WVPC:-<absent>} ($VPCN lines). The relocation did not reach"
    echo "    the stream, so whatever the fences say is b630's result and not"
    echo "    this one's. Refusing to report it as an answer."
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
        echo "    THE STALL IS GONE (order $ORDER: VPC ${WVPC} > PRIMVTX ${WPV};"
        echo "    $SETN SET COMPLETE, no 3/4, no 0/4, no NO SURFACE) but the"
        echo "    control page changed 0/$CHT. Drained and wrote nothing -- a"
        echo "    different fault, and the varying's content is not the question."
    else
        echo "    VERDICT: order_fixed"
        echo "    THE DECLARING DRAW RETIRES WITH THE VPC STATE MOVED."
        echo "    order $ORDER: VPC block at w=$WVPC > PRIMVTX at w=$WPV."
        echo "    $SETN SET COMPLETE, no 3/4, no 0/4, no NO SURFACE, control page"
        echo "    changed $CHG/$CHT."
        echo "    -> THE VPC SIZES ITS ATTRIBUTE RUN AT VPC_ATTR TIME FROM THE"
        echo "       STRIDE IT HOLDS. TOTALATTR must be written AFTER"
        echo "       STRIDE_IN_VPC, which is fd3's order and was not this"
        echo "       driver's. M6.1's varying exists END TO END for the first"
        echo "       time since b623, and the question becomes what it CONTAINS."
        if [[ -n "$DIST" ]]; then
            echo "    -> CONTENT, reported not tested: $DIST distinct, r0/rm $C6"
            if [[ -n "$C6" ]]; then
                set -- $C6
                if [[ "$1" == "$2" && "$4" == "$5" ]]; then
                    echo "       mid == left: the varying arrives but is flat"
                    echo "       within the draw. INTERPOLATION is the next"
                    echo "       question, not existence."
                else
                    echo "       mid != left: THE VARYING CHANGES ACROSS THE DRAW."
                    echo "       That is the first interpolation this port has seen."
                fi
            fi
        fi
    fi
elif (( F34 == 1 && F04 == 10 && NOSURF == 11 )); then
    echo "    VERDICT: wedged_identically"
    echo "    IDENTICAL TO b630, WITH THE ORDER PROVEN CHANGED (VPC block at"
    echo "    w=$WVPC > PRIMVTX at w=$WPV): 3/4 = 1 draw, 0/4 = 10, NO SURFACE"
    echo "    = 11, changed ${CHG:-?}/$CHT, DISTINCT ${DIST:-?}."
    echo "    -> ORDER IS NOT THE AXIS. The varying path is now complete, at"
    echo "       the reference's values, in the reference's order, and it still"
    echo "       deadlocks. Every register fd3_program_emit writes has been"
    echo "       written and the ones that could matter have been varied."
    echo "    -> WHAT REMAINS IS STRUCTURAL, not a field: the binning pass, or"
    echo "       varying storage this driver has never allocated. Do not spend"
    echo "       another boot on a register."
    echo "    -> NOTE FOR THE RECORD: b630's reading was that ldlv's OFF field"
    echo "       is inert. ir3-cat6.xml:247 documents ldlv as 'LoaD Local"
    echo "       Varying -- read directly from varying storage', so identical"
    echo "       bytes at l[8] and l[32] is equally what EMPTY varying storage"
    echo "       looks like. The reader was never the wrong instruction; there"
    echo "       was nothing to read."
else
    echo "    VERDICT: mixed"
    echo "    THE STALL CHANGED SHAPE WITHOUT CLOSING: 3/4 = $F34, 0/4 = $F04,"
    echo "    NO SURFACE = $NOSURF, changed ${CHG:-?}/$CHT, order $ORDER."
    echo "    Neither b630's distribution nor a clean draw. Record the"
    echo "    distribution before the next change."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b631 VPC BLOCK at w=\|PC_PRIM_VTX_CNTL=0x[0-9a-f]* at w=\|b623 SET COMPLETE\|control: fences 3/4, want\|control into the driver\|control histogram:\|NO SURFACE VERDICT' "$L" \
    | tail -8 | cut -c1-260
