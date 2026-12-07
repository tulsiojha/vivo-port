#!/bin/bash
#
# b623 -- THE VARYING CONFIGURATION, ASSEMBLED COMPLETE FOR THE FIRST TIME.
#
# WHAT SIX BOOTS GOT WRONG, AND IT IS ONE THING
#
#   Every boot from b605 to b617 declared one VS output varying and the pipe
#   stalled at the draw that carried the declaration. Each boot blamed a
#   different field. Reading the reference says none of them was wrong about
#   its measurement and all of them were wrong about the conclusion, because
#   the varying configuration is ONE SET of three numbers and no boot ever
#   supplied all three:
#
#     boot   STRIDE_IN_VPC   VPC_ATTR.TOTALATTR   VPC_PACK      outcome
#     b610        2                  0                0         wedge
#     b611        2                  0                0         wedge
#     b615        0                  0                0         wedge
#     b616        0                  1             0x10100       wedge
#     b617        0                  1             0x10100       wedge
#     b623        2                  2             0x20200       this boot
#
#   A stride with no attributes, or attributes with no stride, is not a
#   smaller version of the configuration -- it is a different, contradictory
#   one. That is why six boots wedged IDENTICALLY and none localized the
#   fault, and it is the b614 lesson running backwards: b614 moved two fields
#   at once and could not attribute; these moved one field at a time out of a
#   set that has no valid subset.
#
# WHERE THE NUMBERS COME FROM
#
#   fd3_emit.c:616-619   stride_in_vpc = align(fp->total_in, 4) / 4,
#                        floored at 2 when non-zero
#   fd3_program.c:461-467  TOTALATTR = NUMFPNONPOSVAR = NUMNONPOSVSVAR
#                          = fp->total_in
#   a3xx.xml:1074        the same stride rule in the XML's own words:
#                        "ALIGN(next_outloc - 8, 4) / 4 ... in cases where
#                        you'd expect 1, the blob driver uses 2"
#
#   `total_in` is in COMPONENTS -- fd3 divides it by four to get a stride in
#   vec4s, which fixes the unit without ambiguity. The varying here is r0.xy,
#   A_COMPMASK 3, so total_in is 2 and every count is 2. b616 and b617 wrote 1,
#   on the reading that "one varying is one"; that is the b614 mistake a third
#   time, and a count is not in the units it looks like.
#
# THE INSTRUMENT, WHICH IS WHY THIS BOOT CAN BE READ AT ALL
#
#   b622 used a sampler and could not answer. kIr3FsPosTex builds its UV as
#   `position * c0.x`, c0.x is 0.25, and the varying a vertex program can
#   export is the CLIP position in [-1,1] -- so the UV is in [-0.25,0.25] and
#   the texture splits at 0.5. THE WALK CANNOT REACH THE SPLIT. Both worlds
#   sample the white half, which is the 3930/150/8/8 split b622 measured and
#   could not read (§7.162a's loose end).
#
#   kIr3FsVarCol writes the varying STRAIGHT to the colour and marks the red
#   channel with a constant:
#
#     r0.x <- l[0].x   B          r0.z <- 0.25  R = 0x40
#     r0.y <- l[0].y   G          r0.w <- 1.00  A = 0xff
#
#   so the two worlds are different DWORDS rather than different counts:
#
#     l[0] empty         0xff400000, exactly one distinct dword, `other 0`
#     l[0] the position  R is 0x40 on every dword while B and G sweep with x
#                        and y -- many distinct dwords, a two-axis ramp
#
#   The marker byte is what makes this a CONTENT test. §7.162 already showed a
#   count can be met by values that are not the thing under test.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   BOOTS, retires, DIST > 1, every listed dword carries R 0x40
#     -> THE VARYING EXISTS END TO END. The vertex stage exports r0.xy, the
#        VPC interpolates it, and l[0] delivers it. M6.1 CLOSES: the remaining
#        work is the VALUE (a UV rather than a clip position) and then M6.2,
#        the descriptor. The panel should show a two-axis gradient.
#
#   BOOTS, retires, DIST == 1, value 0xff400000, other 0
#     -> THE CONFIGURATION IS COMPLETE AND l[0] IS STILL EMPTY. Then the
#        render-pass VPC axis is CLOSED for good and the gap is structural:
#        the vertex stage is not exporting at all, and the next rung is the
#        binning pass or the SP's export mechanism -- not another register.
#
#   WEDGES (fences 3/4, rptr frozen, no band draw lands)
#     -> the complete configuration still stalls, so no value in this set is
#        the wedge and the render-pass axis is closed from the other side.
#
#   PANICS (x0 0xfffffff007005490)
#     -> a shape change happened where none was intended. Record it; do not
#        explain it from this build.
#
# ONE VARIABLE, AND IT IS HONESTLY A SET
#
#   The variable is "a complete varying configuration, observed directly". It
#   is a set for two reasons that are stated rather than hidden: (1) the three
#   state values have no valid subset, so no boot can split them -- the table
#   above is five attempts; (2) the instrument had to change or the boot could
#   not be read. A boot proves the SET; if it works, the bisect is by VALUE,
#   which is the only axis this function has (b603-b613: adding or removing a
#   call panics).
#
#   Everything else is b622's: the F5 block writes the declared program, the
#   probe block is dead, gOP2BandTex 1, same call count, same frame, same
#   layer geometry, five instructions and ten dwords in every program so no
#   length or offset register moves.
#
# THE IDENTIFICATION
#
#   The marker is on an unconditional INIT print, never on a line that only
#   appears when the experiment succeeds.
#
#   b623 = 7f43fbda80e6ecaddf82ac04184caa4ea827df4f20c6eb443e55acbdc6442f08
#
TAG="${1:-b623}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b623-b1.img"
MARK="b623 SET-COMPLETE"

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
    local img="$1" bad=0 dump=/tmp/b623-preflight.strings
    local want_sha="7f43fbda80e6ecaddf82ac04184caa4ea827df4f20c6eb443e55acbdc6442f08"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b623)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        857b9dc1*) echo "   that is b622 -- the SAMPLER instrument, which" \
                          "cannot reach the texture's split. Refusing." ;;
        b1c2650b*) echo "   that is b621 -- the telltale boot. Refusing." ;;
        52cf4b03*) echo "   that is b620 -- the F5 block still wrote the" \
                          "sampler. Refusing." ;;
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

    # --- THIS BUILD'S strings, present ---
    if ! grep -qF "$MARK" "$dump"; then
        echo "!! no b623 marker in the image -- this is not b623."; bad=1; fi
    if ! grep -qF "b623 SET COMPLETE VS_OUT0" "$dump"; then
        echo "!! no b623 wiring line -- the varying state block is not this"
        echo "   build, so the gate that proves it RAN would be unreadable."
        bad=1; fi
    if ! grep -qF "b623 band %ux%u var %u" "$dump"; then
        echo "!! no b623 band marker -- the band path is not this build"; bad=1; fi
    if ! grep -qF "b623 VAR %ux%u" "$dump"; then
        echo "!! no b623 VAR line -- the gate for 'the flag took' is gone"; bad=1; fi
    # --- THE PREVIOUS BUILD'S strings, absent. Both directions. ---
    local old
    for old in "b622 L0-ASKED" "b622 band %ux%u var %u" \
               "b603 LINK VS_OUT0" "b603 SCALE c0x"; do
        if grep -qF "$old" "$dump"; then
            echo "!! carries \"$old\" -- an earlier build's string. Refusing."
            bad=1; fi
    done
    # The probe write must stay UNREACHABLE (b620's change, carried forward):
    # a reachable writer can overwrite the program under test, which is the
    # fault that cost b600-b619 (§7.159).
    if grep -qF "b579 PROG at arm draw %u" "$dump"; then
        echo "!! the 'b579 PROG' write is still REACHABLE -- it would overwrite"
        echo "   the program under test. Refusing."; bad=1; fi
    # And the F5 write must still write the DECLARED program (b621's change).
    if ! grep -qF "the DECLARED program (b621)" "$dump"; then
        echo "!! the F5 write does not name the declared program -- b621's"
        echo "   change did not survive. Refusing."; bad=1; fi
    local t
    for t in "b592 rep %u of %u at vsync %u tick %llu" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "b587 M3 surface %u box %u phys 0x%llx" \
             "%s histogram: %u distinct in %u changed dwords"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\""; bad=1; fi
    done

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b623's; SET-COMPLETE marker IN, b622/b621/"
    echo "               b603 markers OUT, probe write UNREACHABLE,"
    echo "               F5 payload = DECLARED, histogram string IN,"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b623: the varying configuration, assembled complete ==="
L="/tmp/${TAG}-live.log"
if [[ "${RESLICE:-0}" == "1" ]]; then
    # Re-read a capture that already exists. A verdict defect is fixed here, not
    # by another boot: the evidence is the log, and a re-flash would spend the
    # phone's time to produce the same bytes with a different timestamp. This
    # branch is FIRST, before the image check and before waiting for fastboot --
    # a reslice must not depend on the phone being in any state at all.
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
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b623.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b623.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b623.log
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
VARL=$(grep -ac 'b623 VAR' "$L")
WIRE=$(grep -ac 'b623 SET COMPLETE VS_OUT0' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
# A wedge prints TWO lines and only the first carries ", want" -- counting
# 'fences 3/4' counted one event twice. Count the event, not the lines.
F34=$(grep -ac 'control: fences 3/4, want' "$L")
LAND4=$(grep -ac 'b587 M3 surface.*landed 4' "$L")
LAND0=$(grep -ac 'b587 M3 surface.*landed 0' "$L")
# A 'landed 0' line that also says `phys 0x0` is a PROBE WITH NO BOUND SURFACE,
# not a draw that failed to land -- the early frames run before the client's
# surface is registered. Counting the two together turns "nothing to read yet"
# into "the draw was dropped", which is a different claim.
LAND0U=$(grep -a 'b587 M3 surface.*landed 0' "$L" | grep -ac 'phys 0x0')

# THE WIRING GATE. This line prints inside the block that writes the four
# registers, so its presence proves the block RAN, and its values prove what it
# wrote. Reading it is what separates "the configuration was wrong" from "the
# configuration was never emitted" -- the b613 lesson.
WLINE=$(grep -a 'b623 SET COMPLETE VS_OUT0' "$L" | tail -1)
WPV=$(printf '%s' "$WLINE" | sed -n 's/.*PRIMVTX 0x\([0-9a-f]*\).*/\1/p')
WATTR=$(printf '%s' "$WLINE" | sed -n 's/.*VPC_ATTR 0x\([0-9a-f]*\).*/\1/p')
WPACK=$(printf '%s' "$WLINE" | sed -n 's/.*VPC_PACK 0x\([0-9a-f]*\).*/\1/p')

# THE CRITERION. The control histogram over the 64-pixel readback box.
HLINE=$(grep -a 'control histogram:' "$L" | tail -1)
DIST=$(printf '%s' "$HLINE" | sed -n 's/.*: \([0-9]\{1,\}\) distinct.*/\1/p')
OTHER=$(printf '%s' "$HLINE" | sed -n 's/.*other \([0-9]\{1,\}\).*/\1/p')
# The four listed buckets, in the order the print site emits them.
DWS=$(printf '%s' "$HLINE" | sed 's/.*-- //' | grep -o '0x[0-9a-f]\{8\}')
HISTLINE=$(grep -an 'control histogram:' "$L" | tail -1 | cut -d: -f1)
WIRELINE=$(grep -an 'b623 SET COMPLETE VS_OUT0' "$L" | head -1 | cut -d: -f1)

# THE CONTENT CHECK. Under BGRA r0.x is byte 0, so byte 2 of the dword is the
# RED channel -- the channel kIr3FsVarCol writes 0.25 into. A dword that is a
# varying value carries 0x40 there; a dword that is anything else does not.
CONTENT_OK=1; CONTENT_N=0; CONTENT_BAD=""
for d in $DWS; do
    v=$((d)); r=$(( (v >> 16) & 0xff ))
    CONTENT_N=$((CONTENT_N + 1))
    if (( r != 0x40 )); then CONTENT_OK=0; CONTENT_BAD="$CONTENT_BAD $d"; fi
done

# The three wiring values are PRINTED with %08x and compared as text, so
# 0x00020200 != "20200" even though they are the same number. b623's first run
# refused a boot whose three values were exactly the ones it asked for, and the
# refusal line printed them side by side with the wanted text -- the defect was
# in the comparison, not the boot. Compare as NUMBERS.
hexn() { local h="${1:-}"; [[ -n "$h" ]] || { echo -1; return; }; echo $((16#$h)); }
NPV=$(hexn "$WPV"); NATTR=$(hexn "$WATTR"); NPACK=$(hexn "$WPACK")
# The wanted values are HEX too. Writing them as bare decimals (242, 10001002,
# 20200) compares 0x20200 against ten-thousand-two-hundred and refuses a correct
# boot a second time -- the same defect one layer down, in the fix.
NPV_W=$((0x242)); NATTR_W=$((0x10001002)); NPACK_W=$((0x20200))

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b623 band draws      : $BAND   (2 per frame: layer A and layer B)"
echo "    'b623 VAR' lines     : $VARL   (MUST be > 0 -- layer B declares)"
echo "    wiring block ran     : $WIRE   (MUST be > 0)"
echo "      PRIMVTX            : 0x${WPV:-?}   (MUST be 242 = stride 2)"
echo "      VPC_ATTR           : 0x${WATTR:-?} (MUST be 10001002)"
echo "      VPC_PACK           : 0x${WPACK:-?} (MUST be 20200)"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34   (the wedge's signature -- must be 0)"
echo "    band landed 4 / 0    : $LAND4 / $LAND0   ($LAND0U of the 0s say phys 0x0 -- no bound surface, not a dropped draw)"
echo "    CONTROL DISTINCT     : ${DIST:-<absent>}   <-- THE CRITERION"
echo "      other (unlisted)   : ${OTHER:-<absent>}"
echo "      dwords             : $(printf '%s' "$DWS" | tr '\n' ' ')"
if (( CONTENT_OK == 1 )); then
    echo "      R==0x40            : $CONTENT_N of $CONTENT_N listed dwords"
else
    echo "      R==0x40            : $((CONTENT_N - $(wc -w <<<"$CONTENT_BAD"))) of $CONTENT_N -- OFFENDERS:$CONTENT_BAD"
fi
echo "      hist line / wiring : ${HISTLINE:-?} / ${WIRELINE:-?}  (hist MUST be later)"
echo
echo "=== reading it ==="
echo
if ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b623. The init marker is absent, and it is"
    echo "    printed unconditionally at init, so its absence is not a dead"
    echo "    boot's silence -- it is the wrong image."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build."
    echo "    -> if the registers are b603's pair (x0 0xfffffff007005490), the"
    echo "       shape rule holds: no call and no condition may change, only"
    echo "       immediates. Every change in this build was a value, so a panic"
    echo "       here is a NEW fact and not the old one."
elif (( BAND == 0 )); then
    echo "    VERDICT: no_band"
    echo "    THE BAND NEVER RAN ($BAND band draws). Nothing about the varying"
    echo "    was tested -- a null about the boot, not about the coordinate."
elif (( VARL == 0 )); then
    echo "    VERDICT: flag_did_not_take"
    echo "    THE FLAG DID NOT TAKE: no 'b623 VAR' line, so layer B never"
    echo "    declared a varying. Check OP2_FB_LAYER_B_VAR."
elif (( WIRE == 0 )); then
    echo "    VERDICT: wiring_absent"
    echo "    THE STATE BLOCK DID NOT RUN. 'b623 VAR' printed, so gOP2BandVar"
    echo "    was set, but the wiring line inside the block did not -- the two"
    echo "    are gated on the same global, so this is a contradiction in the"
    echo "    build, not a property of the GPU. Do not read a GPU result."
elif (( NPV != NPV_W )) || (( NATTR != NATTR_W )) || (( NPACK != NPACK_W )); then
    echo "    VERDICT: wiring_values_wrong"
    echo "    THE BLOCK RAN AND WROTE SOMETHING ELSE: PRIMVTX 0x${WPV:-?}"
    echo "    (want 242), VPC_ATTR 0x${WATTR:-?} (want 10001002), VPC_PACK"
    echo "    0x${WPACK:-?} (want 20200). This boot's whole premise is that"
    echo "    the three agree, so it tested nothing. Fix the values first."
elif (( F34 > 0 )) || (( LAND4 == 0 )); then
    echo "    VERDICT: wedged"
    echo "    THE PIPE STALLED WITH THE COMPLETE CONFIGURATION"
    echo "    (fences 3/4 = $F34, band landed 4 = $LAND4, landed 0 = $LAND0 of"
    echo "    which $LAND0U had no bound surface). The stalled draw is the"
    echo "    CONTROL draw that runs AFTER the band path -- so it is the draw"
    echo "    that inherits the declaration, and it is the b615 signature"
    echo "    exactly: fences 3/4, busy VPC,SP,HLSQ, fault 0x00000000. The"
    echo "    band draws themselves retire, and the ring drains afterwards."
    echo "    THAT IS THE PRE-REGISTERED THIRD OUTCOME AND IT CLOSES AN AXIS:"
    echo "    with stride, TOTALATTR and PACK all at the reference's own values"
    echo "    the pipe still stalls, so NO VALUE IN THIS SET IS THE WEDGE and"
    echo "    the render-pass VPC state is not the contract. Six boots spent on"
    echo "    one field each were six boots on a set with no valid subset -- and"
    echo "    the set, once assembled, is not the answer either."
    echo "    -> Do NOT bisect these three by removal: b613 established that"
    echo "       removing a call from this function panics."
    if (( DIST > 1 )); then
        echo "    AND THE SAME CAPTURE REFUTES b622's 'l[0] IS EMPTY'. The"
        echo "    control histograms at line $HISTLINE all precede the first"
        echo "    wiring line ($WIRELINE), so they describe draws with NO"
        echo "    DECLARATION AT ALL -- and they read $DIST distinct dwords,"
        echo "    every listed one carrying the R 0x40 marker. An empty l[0]"
        echo "    can only produce the single dword 0xff400000."
        echo "    -> b622's sampler could not separate 0 from 0.25 (its UV was"
        echo "       l[0]*0.25 over a texture that is white below u=0.5, so both"
        echo "       return texel (0,0) -- the b602 trap, two worlds one colour)."
        echo "    -> SO THE NEXT RUNG IS THE CHEAP ROUTE b618 PROPOSED, NOT A"
        echo "       VERTEX PROGRAM: read the position out of l[0] with the"
        echo "       declaration REMOVED. The declaration is what wedges; the"
        echo "       slots below it (r0 0..3, clip 4..7) are interpolated anyway."
    fi
elif [[ -z "$DIST" ]]; then
    echo "    VERDICT: no_histogram"
    echo "    NO HISTOGRAM LINE -- the control draw never reported a distinct"
    echo "    count, so there is no criterion. Treat as unverified."
elif [[ -n "$HISTLINE" && -n "$WIRELINE" ]] && (( HISTLINE < WIRELINE )); then
    echo "    VERDICT: population_pre_declaration"
    echo "    THE CRITERION'S POPULATION IS THE WRONG DRAW (histogram line"
    echo "    $HISTLINE, first wiring line $WIRELINE). The control draw runs"
    echo "    BEFORE the band path every frame, so the four control"
    echo "    histograms in this capture all describe a draw that carried NO"
    echo "    varying declaration. The varying question is therefore NOT"
    echo "    answered by them -- but three other things are, and they are"
    echo "    facts rather than a null:"
    echo "      - the wiring block RAN and wrote the reference's set"
    echo "        (PRIMVTX 0x${WPV:-?} VPC_ATTR 0x${WATTR:-?} VPC_PACK 0x${WPACK:-?});"
    echo "      - the pipe did NOT wedge: $RET control draws retired, and the"
    echo "        band's own arms advanced rp (landed 4 = $LAND4, not 0);"
    echo "      - l[0] is NOT ZERO with no declaration at all: the control"
    echo "        page read ${DIST:-?} distinct dwords, not the single"
    echo "        0xff400000 an empty varying would produce."
    echo "    -> The last point REFUTES b622's 'l[0] IS EMPTY'. That reading"
    echo "       came from a sampler whose UV = l[0]*0.25 and whose texture is"
    echo "       white for u < 0.5, so l[0] = 0 AND l[0] = 0.25 both return"
    echo "       texel (0,0). The instrument could not separate them (the b602"
    echo "       trap: two worlds, one colour). kIr3FsVarCol separates them."
    echo "    -> NEXT: put the instrument AFTER the declaration (one change),"
    echo "       or read the band's own page, which is drawn with it."
elif [[ ! "$DIST" =~ ^[0-9]+$ ]]; then
    echo "    VERDICT: unclassified"
    echo "    THE HISTOGRAM LINE DID NOT PARSE (count '${DIST:-<empty>}'). Record"
    echo "    the raw line and do not explain it from this build: a count that is"
    echo "    not a number means the print site changed."
elif (( CONTENT_OK == 0 )); then
    echo "    VERDICT: content_not_marker"
    echo "    THE PAGE VARIES BUT NOT IN THE MARKER CHANNEL. Listed dwords:"
    echo "      $(printf '%s' "$DWS" | tr '\n' ' ')"
    echo "    At least one has R != 0x40, so these are not values kIr3FsVarCol"
    echo "    produced -- the program under test is not the program that ran,"
    echo "    or the channel order is not BGRA. Do not call this a varying."
elif (( DIST == 1 )) && [[ "${DWS}" == "0xff400000" ]] && [[ "${OTHER:-0}" == "0" ]]; then
    echo "    VERDICT: varying_empty"
    echo "    ONE DISTINCT DWORD, 0xff400000, AND NOTHING UNLISTED -- which is"
    echo "    exactly the value kIr3FsVarCol produces from an empty l[0]:"
    echo "    B=0, G=0, R=0x40, A=0xff. THE CONFIGURATION IS COMPLETE AND THE"
    echo "    VARYING IS STILL EMPTY."
    echo "    -> The render-pass VPC axis is CLOSED. No register in this set is"
    echo "       missing, so the vertex stage is not exporting at all and the"
    echo "       next rung is structural: the binning pass, or the SP's export"
    echo "       mechanism. Another VPC register would be the seventh boot on"
    echo "       an axis this one just closed."
elif (( DIST > 1 )) && (( CONTENT_OK == 1 )); then
    echo "    VERDICT: varying_live"
    echo "    $DIST DISTINCT DWORDS AND EVERY LISTED ONE CARRIES R = 0x40."
    echo "    The marker is present on values that differ, which is what an"
    echo "    interpolated varying looks like and what a constant cannot: the"
    echo "    varying exists end to end, VS export -> VPC -> l[0] -> colour."
    echo "    -> M6.1 CLOSES. The panel should show a two-axis gradient; if it"
    echo "       shows one flat colour, the page and the panel disagree and the"
    echo "       PAGE wins on a level while the PANEL wins on presence."
    echo "    -> NEXT: the VALUE. r0.xy is the clip position, not a UV. M6.2"
    echo "       (the descriptor) and a vertex program that writes a real UV"
    echo "       are what turn this into the client's quad."
    echo "    -> CAVEAT, STATED: only the four largest buckets are listed;"
    echo "       'other' = ${OTHER:-?} dwords were not checked for the marker."
    echo "       The conclusion is about the listed population."
else
    echo "    VERDICT: unclassified"
    echo "    A shape the branches above do not cover: DIST ${DIST:-<empty>},"
    echo "    content_ok $CONTENT_OK, dwords $(printf '%s' "$DWS" | tr '\n' ' ')."
    echo "    Record it and do not explain it from this build."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b623 SET-COMPLETE\|b623 SET COMPLETE\|b623 VAR\|b623 band \|control histogram' \
    "$L" | tail -8 | cut -c1-200
