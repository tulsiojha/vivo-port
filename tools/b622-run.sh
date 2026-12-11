#!/bin/bash
#
# b622 -- IS l[0] LIVE? THE QUESTION b618 ASKED AND COULD NOT ANSWER.
#
# WHY IT COULD NOT BE ASKED BEFORE
#
#   b618 put `ldlv r1.xy, l[0], 2` in the declared slot, the page read
#   0xff78ffff, and that was read as "l[0] is empty". It was not: the F5 block
#   had written kIr3FsProbe over the page on the first arm draw, so the program
#   never ran (§7.159). A flat reading is evidence only once the program under
#   test is the program that executes -- which b621 established (§7.161: the
#   declared telltale's four immediates arrived, 0xffbf8040, and the panel
#   turned orange, matching the page byte for byte).
#
# WHAT MAKES THE ANSWER VISIBLE IN THE LOG
#
#   kFsConst's c0.xy is 0.25/0.5, NOT 1/w -- so the UV is position * 0.25. Across
#   the 64-pixel readback box the UV sweeps 0..15.75, i.e. across sixteen texels
#   of a texture that b565 measured to have a boundary. Therefore:
#
#     l[0] EMPTY   UV is (0,0) for every fragment -> one texel -> the control
#                  histogram reads 1 distinct
#     l[0] LIVE    UV varies across the box -> several texels -> the control
#                  histogram reads MORE THAN ONE distinct
#
#   The instrument has a positive control from the immediately preceding boot:
#   b621's constant program read exactly
#
#     control histogram: 1 distinct in 4096 changed dwords -- 0xffbf8040 x4096
#
#   So a 1 here is a measurement, not a dead pipe -- which is exactly what
#   §7.157 could not say when it called this page blind.
#
# THE ORDERING PRECONDITION, WHICH IS THE EASY WAY TO GET THIS WRONG
#
#   The texture state is emitted by op2_c3_shader_bind() only when
#   `gOP2FsTex || gOP2BandTex`, and gOP2FsTex becomes true at the F5 write
#   (`b578 FS SAMPLER`, arm draw 1). In b621 the histogram lines are at
#   1864 1892 1916 1944 1973 and the sampler write is at 1880 -- so the FIRST
#   histogram describes a draw with NO texture state. A `tail -1` happens to be
#   safe here, but only by luck, so this runner ASSERTS the ordering instead:
#   if the histogram line it reads precedes the sampler line, it refuses with
#   its own token. A sampler with no texture bound reads nothing, and nothing
#   reads as "empty" -- a false negative that would look like an answer.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   DIST > 1   l[0] CARRIES A PER-FRAGMENT VALUE. The position IS delivered to
#              the fragment stage's local memory, M6.1's blocker dissolves
#              rather than being built around, and the panel should show a
#              repeating texture pattern rather than one flat colour.
#
#   DIST == 1  and the value is 0x8000ff00 (texel (0,0), green)
#              -> l[0] is the SAME for every fragment: empty, or constant.
#                 Then the varying really does need a destination, and the
#                 next rung is the VPC/VSC delivery, not the program.
#
#   DIST == 1  and any other value
#              -> the sampler returned something that is not the texel at UV
#                 (0,0). Record it; do not explain it from this build.
#
# ONE VARIABLE
#
#   The ten dwords of index 1. Everything else is b621's: the F5 block writes
#   the declared program, the probe block is dead, OP2_FB_LAYER_B_VAR 0,
#   gOP2BandTex 1, no wiring, no declaration, same call count, same frame.
#   Five instructions, ten dwords, so no length or offset register moves.
#
# THE IDENTIFICATION
#
#   The marker is on an unconditional INIT print, never on a line that only
#   appears when the experiment succeeds.
#
#   b622 = 857b9dc1a5d8afc4602e92dcb9eee1c1fd9613587389367905662c77114c0c93
#
TAG="${1:-b622}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b622-b1.img"
MARK="b622 L0-ASKED"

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
    local img="$1" bad=0 dump=/tmp/b622-preflight.strings
    local want_sha="857b9dc1a5d8afc4602e92dcb9eee1c1fd9613587389367905662c77114c0c93"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b622)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        b1c2650b*) echo "   that is b621 -- its program was the telltale and it" \
                          "did not read l[0]. Refusing." ;;
        52cf4b03*) echo "   that is b620 -- the F5 block still wrote the" \
                          "sampler. Refusing." ;;
        7c70cab8*) echo "   that is b619 -- the probe won. Refusing." ;;
        8c9bfeec*) echo "   that is b618 -- the probe won. Refusing." ;;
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
        echo "!! no b622 marker in the image -- this is not b622."; bad=1; fi
    if ! grep -qF "b622 band %ux%u var %u" "$dump"; then
        echo "!! no b622 band marker -- the band path is not this build"; bad=1; fi
    if grep -qF "b621 DECLARED-WINS" "$dump"; then
        echo "!! carries b621's marker -- that is the TELLTALE boot, which never"
        echo "   read l[0]. Refusing."; bad=1; fi
    if grep -qF "b603 SCALE c0x" "$dump"; then
        echo "!! carries \"b603 SCALE c0x\" -- the scale is separately fatal"
        echo "   (b603/b606/b607 all panicked with it). Refusing."; bad=1; fi
    local t
    for t in "b592 rep %u of %u at vsync %u tick %llu" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "b587 M3 surface %u box %u phys 0x%llx" \
             "%s histogram: %u distinct in %u changed dwords"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\""; bad=1; fi
    done
    # The varying wiring must still be COMPILED (it is the control we are
    # deliberately not using), but it must not RUN.
    if ! grep -qF "b603 VAR %ux%u -- the FS reads the varying" "$dump"; then
        echo "!! the varying wiring is not even compiled in -- this build is"
        echo "   not b622 with var 0, it is something else."; bad=1; fi
    # The probe write must stay UNREACHABLE (b620's change, carried forward).
    if grep -qF "b579 PROG at arm draw %u" "$dump"; then
        echo "!! the 'b579 PROG' write is still REACHABLE -- something can set"
        echo "   gOP2C3Prog again and would overwrite the program under test."
        echo "   Refusing."; bad=1; fi
    # And the F5 write must still write the DECLARED program (b621's change).
    if ! grep -qF "the DECLARED program (b621)" "$dump"; then
        echo "!! the F5 write does not name the declared program -- b621's"
        echo "   change did not survive. Refusing."; bad=1; fi
    if grep -qF "kIr3SamTex, slot 14" "$dump"; then
        echo "!! the F5 write still names kIr3SamTex. Refusing."; bad=1; fi

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b622's; L0-ASKED marker IN, b621 marker OUT,"
    echo "               F5 payload = DECLARED, probe write UNREACHABLE,"
    echo "               histogram string IN, cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b622: is l[0] live -- the l[0] sampler, with a controllable stage ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b622.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b622.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b622.log
fi
fb "$FB" reboot >/dev/null 2>&1
L="/tmp/${TAG}-live.log"
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L")
P=$(grep -ac 'OP2 PANIC' "$L")
BAND=$(grep -ac 'b622 band ' "$L")
VARL=$(grep -ac 'b603 VAR' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
F34=$(grep -ac 'control: fences 3/4' "$L")
LAND4=$(grep -ac 'b587 M3 surface.*landed 4' "$L")
LAND0=$(grep -ac 'b587 M3 surface.*landed 0' "$L")
# THE CRITERION. The control histogram's distinct count over the 64-pixel box.
DIST=$(grep -a 'control histogram:' "$L" | tail -1 |
       sed 's/.*: \([0-9]*\) distinct.*/\1/')
HV=$(grep -a 'control histogram:' "$L" | tail -1 |
     sed 's/.*-- 0x\([0-9a-f]*\) x[0-9]*.*/\1/')
HIST=$(grep -a 'control histogram:' "$L" | tail -1 | sed 's/.*-- //')
# THE ORDERING PRECONDITION. The texture state is emitted only once gOP2FsTex is
# true, which happens at the F5 write. A histogram from before that line
# describes a draw with no texture bound, and a sampler with no texture reads
# nothing -- which reads as "empty" and is not an answer.
HISTLINE=$(grep -an 'control histogram:' "$L" | tail -1 | cut -d: -f1)
SAMPLERLINE=$(grep -an 'b578 FS SAMPLER' "$L" | head -1 | cut -d: -f1)
DECL=$(grep -a 'b554 DECLARE' "$L" | tail -1)
PROG=$(printf '%s' "$DECL" | sed -n 's/.*-> prog \(-\{0,1\}[0-9]\{1,\}\).*/\1/p')
PROBEW=$(grep -ac 'b579 PROG' "$L")
REGN=$(grep -ac 'b579 REGIONS' "$L")
REGLBL=$(grep -a 'b579 REGIONS' "$L" | tail -1 |
         sed 's/.*prog \([A-Z-]*\) .*/\1/')
SAMPLERN=$(grep -ac 'b578 FS SAMPLER' "$L")
if grep -aq 'b578 FS SAMPLER.*the DECLARED program' "$L"; then
    SAMPLERLBL=DECLARED
elif grep -aq 'b578 FS SAMPLER.*kIr3SamTex' "$L"; then
    SAMPLERLBL=kIr3SamTex
else
    SAMPLERLBL=""
fi
# The band page, reported for corroboration and NOT used as the criterion: the
# readback box is 64x64 at the top-left, so its UV spans 0..15.75 either way and
# its first dword is the same texel in both worlds.
BFIRST=$(grep -a 'b587 M3 surface' "$L" | tail -1 |
         sed 's/.*first 0x\([0-9a-f]*\).*/\1/')

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b622 band draws      : $BAND   (2 per frame: layer A and layer B)"
echo "    'b603 VAR' lines     : $VARL   (MUST be 0 -- nothing is declared)"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34   (the wedge's signature -- must be 0)"
echo "    band landed 4 / 0    : $LAND4 / $LAND0"
echo "    CONTROL DISTINCT     : ${DIST:-<absent>}   <-- THE CRITERION"
echo "      first value        : ${HV:-<absent>}  (0x8000ff00 = texel (0,0))"
echo "      histogram          : ${HIST:-<absent>}"
echo "      hist line / sampler: ${HISTLINE:-?} / ${SAMPLERLINE:-?}  (hist MUST be later)"
echo "    band page first      : ${BFIRST:-<absent>}  (corroboration only)"
echo "    FS program selected  : prog ${PROG:-<no DECLARE line>}  (MUST be 1)"
echo "    'b579 PROG' writes   : $PROBEW  (dead code -- must be 0, and is)"
echo "    arm block label      : ${REGLBL:-<absent>}  (MUST be DECLARED)"
echo "    F5 write payload     : ${SAMPLERLBL:-<absent>}  (MUST be DECLARED, $SAMPLERN line(s))"
echo
echo "=== reading it ==="
echo
if [[ -z "$DIST" && "$P" == "0" ]]; then
    echo "    VERDICT: no_histogram"
    echo "    NO HISTOGRAM LINE -- the control draw never reported a distinct"
    echo "    count, so there is no criterion. Treat as unverified."
elif ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b622. The init marker is absent, and it is"
    echo "    printed unconditionally at init, so its absence is not a dead"
    echo "    boot's silence -- it is the wrong image."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. Record it as a new outcome; do not explain it from"
    echo "    this build."
    echo "    -> if the registers are b603's pair (x0 0xfffffff007005490), the"
    echo "       shape rule holds and the next attempt must change no call and"
    echo "       no condition -- only immediates."
elif (( BAND == 0 )); then
    echo "    VERDICT: no_band"
    echo "    THE BAND NEVER RAN ($BAND band draws). Nothing about l[0] was"
    echo "    tested -- a null about the boot, not about the coordinate."
elif (( VARL > 0 )); then
    echo "    VERDICT: flag_did_not_take"
    echo "    THE FLAG DID NOT TAKE: $VARL 'b603 VAR' lines, so a varying was"
    echo "    declared after all. Check OP2_FB_LAYER_B_VAR."
elif [[ "$PROG" != "1" ]]; then
    echo "    VERDICT: prog_not_selected"
    echo "    THE l[0] SAMPLER DID NOT RUN. The DECLARE line reads prog"
    echo "    ${PROG:-<none>}, and kIr3FsPosTex is index 1."
elif [[ "$REGLBL" != "DECLARED" ]]; then
    echo "    VERDICT: arm_block_still_wrote"
    echo "    gOP2C3Prog is not 0 (label reads ${REGLBL:-<absent>}), so the arm"
    echo "    block is live and could overwrite the program under test."
elif [[ "$SAMPLERN" -eq 0 ]]; then
    echo "    VERDICT: f5_write_absent"
    echo "    THE F5 WRITE NEVER RAN. The texture state is emitted only after"
    echo "    it, so any sample this boot made had no texture bound."
elif [[ "$SAMPLERLBL" != "DECLARED" ]]; then
    echo "    VERDICT: sampler_payload_unchanged"
    echo "    THE F5 WRITE STILL WROTE ${SAMPLERLBL:-something else}, so the page"
    echo "    holds a program that is not the declared one."
elif [[ -n "$SAMPLERLINE" && -n "$HISTLINE" ]] && (( HISTLINE < SAMPLERLINE )); then
    echo "    VERDICT: histogram_before_texture_state"
    echo "    THE HISTOGRAM PRECEDES THE TEXTURE STATE (line $HISTLINE vs"
    echo "    $SAMPLERLINE), so the draw it describes had no texture bound. A"
    echo "    sampler with no texture reads nothing, and nothing reads as"
    echo "    'empty' -- this is the false negative this precondition exists to"
    echo "    catch. Read the LAST histogram that follows the sampler line."
elif [[ ! "$DIST" =~ ^[0-9]+$ ]]; then
    echo "    VERDICT: unclassified"
    echo "    THE HISTOGRAM LINE DID NOT PARSE (count '${DIST:-<empty>}'). Record"
    echo "    the raw line and do not explain it from this build: a count that is"
    echo "    not a number means the print site changed, not that l[0] is empty."
elif (( DIST > 1 )); then
    echo "    VERDICT: l0_live"
    echo "    THE CONTROL PAGE HOLDS $DIST DISTINCT DWORDS."
    echo "    SOMETHING VARIES PER FRAGMENT. That is the measurement, and it is"
    echo "    not the same as 'l[0] is live': the pre-registered criterion says"
    echo "    the page stops being uniform, and it did."
    echo "    -> CHECK THE VALUES BEFORE BELIEVING THE ATTRIBUTION. A texture"
    echo "       walk must show texels the texture actually holds: white"
    echo "       0xffffffff left of x=8, BLACK 0x00000000 right of it, and"
    echo "       0x8000ff00 at (4,8) -- the dword b620 measured this same"
    echo "       sampler returning. If those do not appear, the variation is not"
    echo "       a texture walk and l[0] is NOT established."
    echo "    -> M6.1 dissolves only if the values are texels."
elif [[ -n "$DIST" ]] && (( DIST == 1 )) && [[ "$HV" == "8000ff00" ]]; then
    echo "    VERDICT: l0_empty"
    echo "    ONE DISTINCT DWORD, AND IT IS 0x8000ff00 -- texel (0,0), green."
    echo "    Every fragment sampled the same texel, so l[0] is the SAME for"
    echo "    every fragment: empty, or a constant that is not the coordinate."
    echo "    -> The varying needs a destination that l[0] does not provide, and"
    echo "       the next rung is VPC/VSC delivery, not another program."
    echo "    -> NOTE: 'empty' and 'clip space' both land here. Dropping the two"
    echo "       muls and sampling the raw value separates them."
elif [[ -n "$DIST" ]] && (( DIST == 1 )); then
    echo "    VERDICT: l0_flat_other"
    echo "    ONE DISTINCT DWORD, VALUE ${HV:-<unknown>}, which is not texel"
    echo "    (0,0). The sampler returned something else -- record the value and"
    echo "    do not explain it from this build."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b622 L0-ASKED\|b554 DECLARE\|b552 FS PROG\|b578 FS SAMPLER\|control histogram' \
    "$L" | tail -8 | cut -c1-200
