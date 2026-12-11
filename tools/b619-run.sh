#!/bin/bash
#
# b619 -- DOES A PROGRAM'S r0 REACH THE PAGE AT ALL?
#
# WHERE b618 LEFT IT, AND WHAT ITS RESULT ACTUALLY SAID
#
#   b618 put `ldlv r1.xy, l[0], 2` in the slot the plugin's name selects and the
#   band's page read 0xff78ffff. That was read as "flat, so l[0] is empty", and
#   then as "the page is blind". Both readings were wrong, and the log said so in
#   its own words the whole time:
#
#     b584 C arm 120 off 0 c0z 0x3ef10000 expect 0xff78ffff
#
#   That line prints the page byte the ARM CONSTANT predicts, and it predicted
#   the band page exactly. c0.z = 0x3ef10000 is 0.470703125, which is 0x78 after
#   the unorm conversion; the four bytes of 0xff78ffff are r0 = (1, 1, c0.z,
#   c1.x). There is exactly one program in the tree that computes that:
#   kIr3FsProbe.
#
#   And kIr3FsProbe is written to the SAME PAGE by the F5 arm block:
#   op2_gpu8916_draw_arm has `const bool wantProbe = true;` (:22078), left over
#   from b582 where the probe was deliberately fixed so that "the boot's only
#   moving part is c0.z". It was never restored. So b618 did not test l[0]; it
#   tested kIr3FsProbe for the thirty-seventh time.
#
#   This is b604's defect class exactly: a term that was correct for one
#   experiment and outlived it.
#
# THE QUESTION THIS ROUND ASKS
#
#   Before any value can be attributed to a program, the boot has to show that
#   the program's r0 reaches the page at all. b618's evidence cannot distinguish
#   "the program ran and produced this" from "another program ran". So the
#   program is now one whose output nothing else in the tree can produce:
#
#     mov r0.x, 0.25   byte0 = 0x40
#     mov r0.y, 0.50   byte1 = 0x80
#     mov r0.z, 0.75   byte2 = 0xbf
#     mov r0.w, 1.00   byte3 = 0xff
#
#   Four distinct immediates, one per channel, every one exact in binary and
#   rounding cleanly to its byte (0.25 -> 63.75, 0.5 -> 127.5, 0.75 -> 191.25,
#   1.0 -> 255). The dword is 0xffbf8040, and it has never appeared in any
#   capture this project holds -- checked against every /tmp/b5*-live.log and
#   /tmp/b6*-live.log, not assumed.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   0xffbf8040  ALL FOUR BYTES.
#     -> The program ran from instruction 0 and its r0 reaches the page. The
#        witness is ALIVE, b618's flat reading was the probe and not l[0], and
#        the next boot re-asks the l[0] question with the probe out of the way.
#
#   0xffbf????  THE HIGH HALF ONLY.
#     -> The fetch enters at instruction 2, so instructions 0 and 1 never
#        execute. That is b546/b551's claim; b396 argues against it (a four-mov
#        program at the FS page's offset 0 produced 0xffffffff, which entry at 2
#        could not). This boot separates them, and if entry really is 2 then
#        every program this driver has written since b551 has been running its
#        last three instructions and the whole program table needs re-reading.
#
#   0xff78ffff  UNCHANGED.
#     -> The probe is still winning, or the page the FS reads is not the page
#        drawPrepare() writes. The witness is DEAD by a value that no sampler
#        and no immediate program can produce. Then the next rung is the page
#        identity itself -- b543's `fsObjStart = shaderPhys` hard-code -- not
#        another program.
#
#   Every outcome is a different world, and the third one is the only one that
#   says "fix the instrument" rather than "answer the question".
#
# ONE VARIABLE
#
#   Everything except the program's ten dwords is b618's: OP2_FB_LAYER_B_VAR 0,
#   gOP2BandTex 1 (the texture state stays ON even though the telltale does not
#   sample -- turning it off would change the packet length too and make two
#   variables out of one), no wiring, no declaration, same call count, same
#   frame. §7.149's shape rule is untouched.
#
# THE IDENTIFICATION
#
#   The marker is on an unconditional INIT print, never on a line that only
#   appears when the experiment succeeds -- a marker that needs the thing under
#   test to work is not an identity check.
#
#   b619 = 7c70cab8332c7bc009334f63d36340c6413e9ea149fec9d116ff21bd15eb7824
#
TAG="${1:-b619}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b619-b1.img"
MARK="b619 TELLTALE"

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
    local img="$1" bad=0 dump=/tmp/b619-preflight.strings
    local want_sha="7c70cab8332c7bc009334f63d36340c6413e9ea149fec9d116ff21bd15eb7824"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b619)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        8c9bfeec*) echo "   that is b618 -- its page read 0xff78ffff, which is" \
                          "the PROBE's output. Refusing." ;;
        12553464*) echo "   that is b617 -- it STALLS. Refusing." ;;
        00a628e4*) echo "   that is b616 -- it STALLS. Refusing." ;;
        33f8853f*) echo "   that is b614 -- the baseline, and its FS is a" \
                          "constant. Refusing." ;;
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

    if ! grep -qF "$MARK" "$dump"; then
        echo "!! no b619 marker in the image -- this is not b619."; bad=1; fi
    if ! grep -qF "b619 band %ux%u var %u" "$dump"; then
        echo "!! no b619 band marker -- the band path is not this build"; bad=1; fi
    if grep -qF "b618 FS ldlv" "$dump"; then
        echo "!! carries b618's marker -- that is the image that measured the" \
             "PROBE and called it l[0]. Refusing."; bad=1; fi
    if grep -qF "b603 SCALE c0x" "$dump"; then
        echo "!! carries \"b603 SCALE c0x\" -- the scale is separately fatal"
        echo "   (b603/b606/b607 all panicked with it). Refusing."; bad=1; fi
    local t
    for t in "b592 rep %u of %u at vsync %u tick %llu" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "b587 M3 surface %u box %u phys 0x%llx"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\""; bad=1; fi
    done
    # The varying wiring must still be COMPILED (it is the control we are
    # deliberately not using), but it must not RUN: the VAR line is gated on the
    # flag this round sets to 0, so its absence from the capture is a
    # measurement and its presence would mean the flag did not take.
    if ! grep -qF "b603 VAR %ux%u -- the FS reads the varying" "$dump"; then
        echo "!! the varying wiring is not even compiled in -- this build is"
        echo "   not b619 with var 0, it is something else."; bad=1; fi

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b619's; TELLTALE marker IN, b618 marker OUT,"
    echo "               SCALE OUT, cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b619: the telltale -- does a program's r0 reach the page ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b619.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b619.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b619.log
fi
fb "$FB" reboot >/dev/null 2>&1
L="/tmp/${TAG}-live.log"
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L")
P=$(grep -ac 'OP2 PANIC' "$L")
BAND=$(grep -ac 'b619 band ' "$L")
VARL=$(grep -ac 'b603 VAR' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
F34=$(grep -ac 'control: fences 3/4' "$L")
LAND4=$(grep -ac 'b587 M3 surface.*landed 4' "$L")
LAND0=$(grep -ac 'b587 M3 surface.*landed 0' "$L")
# THE BAND'S OWN PAGE IS THE WITNESS THIS ROUND, not the control histogram.
# b618 showed the control page is gated `gOP2DrawSeen < 10` while the control
# line prints on every draw, so the runner's two `tail -1`s compared DIFFERENT
# DRAWS (§7.157a). The band page is printed once per band draw and is the page
# the band's program actually colours, so it is the one to read.
BFIRST=$(grep -a 'b587 M3 surface' "$L" | tail -1 |
         sed 's/.*first 0x\([0-9a-f]*\).*/\1/')
BCHG=$(grep -a 'b587 M3 surface' "$L" | tail -1 |
       sed 's/.*changed \([0-9]*\)\/.*/\1/')
BHI=${BFIRST:0:4}
BLO=${BFIRST:4:4}
DIST=$(grep -a 'control histogram:' "$L" | tail -1 |
       sed 's/.*: \([0-9]*\) distinct.*/\1/')
HIST=$(grep -a 'control histogram:' "$L" | tail -1 | sed 's/.*-- //')
# THE DISCRIMINATOR. kIr3FsTelltale is reached only if the plugin's declared
# name resolved to index 1. If it did not, gOP2FsProg stays 0 and the boot runs
# kIr3MovOne -- a constant, which reads uniform for a reason that has nothing to
# do with the witness.
DECL=$(grep -a 'b554 DECLARE' "$L" | tail -1)
PROG=$(printf '%s' "$DECL" | sed -n 's/.*-> prog \(-\{0,1\}[0-9]\{1,\}\).*/\1/p')
# Was the probe write this round is trying to get out of the way still made?
PROBEW=$(grep -ac 'b579 PROG' "$L")

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b619 band draws      : $BAND   (2 per frame: layer A and layer B)"
echo "    'b603 VAR' lines     : $VARL   (MUST be 0 -- nothing is declared)"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34   (the wedge's signature -- must be 0)"
echo "    band landed 4 / 0    : $LAND4 / $LAND0"
echo "    BAND PAGE first      : ${BFIRST:-<absent>}   <-- THE CRITERION"
echo "      high half          : ${BHI:-?}   (ffbf = instr 2 and 3 ran)"
echo "      low half           : ${BLO:-?}   (8040 = instr 0 and 1 ran too)"
echo "    band page changed    : ${BCHG:-?}"
echo "    control histogram    : ${DIST:-<absent>} distinct / ${HIST:-<absent>}"
echo "    FS program selected  : prog ${PROG:-<no DECLARE line>}  (MUST be 1)"
echo "    'b579 PROG' writes   : $PROBEW  (the probe write, once at arm 2)"
echo "    DECLARE line         : ${DECL:-<absent>}"
echo
echo "=== reading it ==="
echo
if [[ -z "$BFIRST" && "$P" == "0" ]]; then
    echo "    VERDICT: no_band_page"
    echo "    NO BAND PAGE LINE -- nothing reported the page the band drew into."
    echo "    Treat this as unverified: without the page there is no criterion."
elif ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b619. The init marker is absent, and it is"
    echo "    printed unconditionally at init, so its absence is not a dead"
    echo "    boot's silence -- it is the wrong image."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build."
    echo "    -> if the registers are b603's pair (x0 0xfffffff007005490), the"
    echo "       shape rule holds and the next attempt must change no call and"
    echo "       no condition -- only the program's dwords."
elif (( BAND == 0 )); then
    echo "    VERDICT: no_band"
    echo "    THE BAND NEVER RAN ($BAND band draws). Nothing about the witness"
    echo "    was tested -- a null about the boot, not about the page."
elif (( VARL > 0 )); then
    echo "    VERDICT: flag_did_not_take"
    echo "    THE FLAG DID NOT TAKE: $VARL 'b603 VAR' lines, so a varying was"
    echo "    declared after all. Check OP2_FB_LAYER_B_VAR."
elif [[ "$PROG" != "1" ]]; then
    echo "    VERDICT: prog_not_selected"
    echo "    THE TELLTALE DID NOT RUN. The DECLARE line reads prog"
    echo "    ${PROG:-<none>}, and kIr3FsTelltale is index 1."
    echo "    -> anything the page says now is a fact about kIr3MovOne, not"
    echo "       about the witness. Fix the selection first."
elif [[ "$BFIRST" == "ffbf8040" ]]; then
    echo "    VERDICT: telltale_landed"
    echo "    THE PAGE HOLDS 0xffbf8040 -- ALL FOUR BYTES OF THE TELLTALE."
    echo "    -> THE WITNESS IS ALIVE. A program's r0 reaches this page, from"
    echo "       instruction 0, with no varying declared and nothing wedged."
    echo "    -> AND b618'S FLAT READING WAS THE PROBE, NOT l[0]. The"
    echo "       0xff78ffff it reported is the arm constant's own value,"
    echo "       predicted in the log by 'b584 C arm 120 ... expect 0xff78ffff'."
    echo "    -> so the l[0] question is UNANSWERED rather than answered"
    echo "       negatively, and it is cheap to re-ask: put the ldlv back in"
    echo "       this slot, now that a program's output is known to arrive."
    echo "    -> what this does NOT say: whether drawPrepare()'s write or the"
    echo "       arm block's is the one the FS executes. It says the value"
    echo "       under test arrived, which is what was in doubt."
elif [[ "$BHI" == "ffbf" ]]; then
    echo "    VERDICT: entry_at_2"
    echo "    THE PAGE HOLDS ${BFIRST}: the HIGH half is the telltale's"
    echo "    instructions 2 and 3, and the low half is not instructions 0 and 1."
    echo "    -> THE FETCH ENTERS AT INSTRUCTION 2. b546/b551 said so and b396"
    echo "       argued against it (a four-mov program at the FS page's offset 0"
    echo "       gave 0xffffffff, which entry at 2 could not produce). This boot"
    echo "       is the direct test and it has decided."
    echo "    -> if that is right, every program this driver has written since"
    echo "       b551 has been running its LAST THREE instructions, and the"
    echo "       program table has to be re-read from that fact -- including"
    echo "       b618's ldlv, which sat at instruction 0 and never executed."
    echo "    -> the fix is bytes, not registers: two nop pairs in front, which"
    echo "       is exactly what kIr3FsPad2XY already is."
elif [[ "$BFIRST" == "ff78ffff" ]]; then
    echo "    VERDICT: probe_still_wins"
    echo "    THE PAGE STILL HOLDS 0xff78ffff -- the PROBE's output, unchanged."
    echo "    -> the telltale's dword cannot be produced by kIr3FsProbe, by a"
    echo "       sampler, or by any constant in this driver, so this is not a"
    echo "       near miss: the program in the table is NOT what executed."
    echo "    -> the F5 arm block writes kIr3FsProbe to the same page"
    echo "       ('wantProbe = true', :22078, a b582 constant never restored)."
    echo "       This outcome says its write is the LAST one, i.e. it happens"
    echo "       after drawPrepare()'s -- so gating it is the next move."
    echo "    -> do NOT read this as 'the page is blind'. The page reported a"
    echo "       value the log itself predicted; it is reading something real."
    echo "       The fault is which program ran, not whether the page works."
else
    echo "    VERDICT: unclassified"
    echo "    THE PAGE HOLDS ${BFIRST}, WHICH IS NONE OF THE THREE PREDICTIONS."
    echo "    -> not 0xffbf8040 (all four bytes), not ffbf???? (entry at 2),"
    echo "       not 0xff78ffff (the probe). Before interpreting it, check the"
    echo "       band's own 'landed' count: a value from a draw that did not"
    echo "       retire is not a measurement."
    echo "    -> histogram: ${HIST:-?}"
fi
echo
echo "=== b619 done. $L is the evidence; b618's is /tmp/b618-live.log ==="
