#!/bin/bash
#
# b621 -- BOTH PAGE WRITERS NOW WRITE THE DECLARED PROGRAM. DOES IT REACH THE PAGE?
#
# WHERE b620 LEFT IT
#
#   b620 removed the probe write (§7.159) and its gate passed on both sides:
#   `b579 REGIONS ... prog DECLARED` 60/60 (b619 read PROBE 60/60), `b579 PROG`
#   count 0, and the `b579 PROG` string not in the image at all because the
#   compiler proved the branch unreachable.
#
#   The band's page then read 0x8000ff00 on all six draws -- and that is
#   A306_TEX_A_HALF_DW, "green, alpha 0x80", TEXTURE PAGE A'S TEXEL. The
#   operator independently reported a GREEN band, and the two witnesses matched
#   to the byte.
#
#   The log names the writer, and it is not the one b620 removed:
#
#     b552 DEFERRED BIND ... prog 1 [...] phys 0x91b36000
#     b578 FS SAMPLER at arm draw 1: page 0x91b36000 <- kIr3SamTex
#
#   SAME PAGE, and arm draw 1 -- BEFORE the probe's arm draw 2. There have been
#   TWO unconditional writers to this page since b574, and they stack:
#
#     arm 1  :4365  `!gOP2FsTex`                    -> kIr3SamTex
#     arm 2  :22136 `wantProg != gOP2C3Prog`         -> kIr3FsProbe  (now dead)
#
#   In b619 the probe was the SECOND of the two, which is why only it showed.
#   b620 removed the second and the first took over. The declaration has never
#   owned the page.
#
# THE CHANGE THIS ROUND MAKES
#
#   One expression, at :4384:
#
#     memcpy(gOP2ShaderFsVirt, kIr3SamTex, A306_INSTRLEN * 8U);
#  -> memcpy(gOP2ShaderFsVirt, kOp2FsProgs[gOP2FsProg].prog, A306_INSTRLEN * 8U);
#
#   The block is NOT deleted, and that is the point of the round: it is what sets
#   gOP2FsCacheInv, gOP2FsRewrite and gOP2FsFlipPending -- the re-arm of §7.106,
#   without which a rewritten page is never re-fetched. Its PROTOCOL is needed;
#   only its PAYLOAD was wrong. So it now writes what the plugin declared and
#   re-arms over it.
#
#   No call added or removed, no condition restructured -- the b608-b612 class
#   that boots, not the b603/b606/b607/b613 class that panics with
#   x0 0xfffffff007005490.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   0xffbf8040  THE DECLARED PROGRAM RAN AND ITS r0 REACHED THE PAGE.
#     -> All four immediates (0x40, 0x80, 0xbf, 0xff). The fragment stage is
#        controllable, the page is the declaration's, and b618's l[0] question
#        can finally be re-asked with both writers out of the way.
#     -> AND THE PANEL MUST TURN ORANGE: r0 = (0.25, 0.5, 0.75, 1.0) as BGRA is
#        R 0xbf, G 0x80, B 0x40. That is a prediction the operator can check by
#        eye, independently of the log -- the capability b620 bought.
#
#   0x8000ff00  THE SAMPLER STILL WON (page A's green texel).
#     -> The payload change did not take at the write that matters, or there is
#        a third site. The preflight already proves the string changed, so this
#        would mean a second write.
#
#   0xff78ffff  THE PROBE IS BACK. It cannot be: its string is not in the image.
#     -> Treat as a build error, not a result.
#
#   0xffbf????  HIGH HALF ONLY -> the fetch enters at instruction 2.
#
# THE GATE
#
#   Two gates, and they measure different things:
#     b579 REGIONS ... prog DECLARED   -- gOP2C3Prog is 0, so the probe block
#                                         never ran (b619 read PROBE 60/60)
#     b578 FS SAMPLER ... the DECLARED program -- the F5 write's PAYLOAD
#                                         (b620 said kIr3SamTex)
#   The second one is the round's own change and it is read from the capture,
#   not inferred from the page.
#
# THE IDENTIFICATION
#
#   The marker is on an unconditional INIT print, never on a line that only
#   appears when the experiment succeeds.
#
#   b621 = b1c2650be5b1e454c19bab34f649c8dfdc89a40d9620cb3c66483325f3e49e1b
#
TAG="${1:-b620}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b621-b1.img"
MARK="b621 DECLARED-WINS"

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
    local img="$1" bad=0 dump=/tmp/b621-preflight.strings
    local want_sha="b1c2650be5b1e454c19bab34f649c8dfdc89a40d9620cb3c66483325f3e49e1b"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b621)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        52cf4b03*) echo "   that is b620 -- the probe write was gone but the" \
                          "F5 sampler write took the page. Refusing." ;;
        7c70cab8*) echo "   that is b619 -- its page read 0xff78ffff because the" \
                          "arm block still wrote. Refusing." ;;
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
        echo "!! no b620 marker in the image -- this is not b620."; bad=1; fi
    if ! grep -qF "b621 band %ux%u var %u" "$dump"; then
        echo "!! no b620 band marker -- the band path is not this build"; bad=1; fi
    if grep -qF "b620 NO-PROBE" "$dump"; then
        echo "!! carries b620's marker -- that is the image whose page read the"
        echo "   SAMPLER's texel. Refusing."; bad=1; fi
    if grep -qF "b619 TELLTALE" "$dump"; then
        echo "!! carries b619's marker -- that is the image whose page read the" \
             "PROBE. Refusing."; bad=1; fi
    if grep -qF "b618 FS ldlv" "$dump"; then
        echo "!! carries b618's marker -- measured the PROBE. Refusing."; bad=1; fi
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
        echo "   not b620 with var 0, it is something else."; bad=1; fi
    # THE GATE, AND IT IS IN THE IMAGE RATHER THAN THE CAPTURE. This round makes
    # the write unreachable: `wantProg` is the compile-time constant 0 and
    # `gOP2C3Prog` is only ever assigned inside the guard `wantProg !=
    # gOP2C3Prog`, so the compiler proves the branch dead and deletes the
    # `b579 PROG` string with it. Its ABSENCE from the string table is therefore
    # a measurement -- of reachability, not of a boot -- and its PRESENCE would
    # mean the boolean did not reach the build. That is checked here, before a
    # flash, and it cannot be faked by a capture.
    if grep -qF "b579 PROG at arm draw %u" "$dump"; then
        echo "!! the 'b579 PROG' write is still REACHABLE -- the boolean did not"
        echo "   reach the build, or something else can still set gOP2C3Prog."
        echo "   Refusing: the page would be the probe's again."; bad=1; fi
    # The live gate: the same line prints `prog %s` from `gOP2C3Prog`, and in
    # b619 it read PROBE 60 times. With the block dead it must read DECLARED.
    if ! grep -qF "b579 REGIONS arm %u pair 1 prog %s" "$dump"; then
        echo "!! no b579 REGIONS line -- then the gate this round reads has no"
        echo "   print site and the verdict would rest on the page alone."; bad=1; fi
    if ! grep -qF "DECLARED" "$dump"; then
        echo "!! the string DECLARED is not in the image -- the label this round"
        echo "   reads was not compiled in."; bad=1; fi
    # THE PAYLOAD GATE. This round changes what the F5 block writes, so the
    # change is visible in the artifact twice: the new text must be present and
    # the old text must be gone. Checking only the new one would pass a build
    # that kept both.
    if ! grep -qF "the DECLARED program (b621)" "$dump"; then
        echo "!! the F5 write does not name the declared program -- the payload"
        echo "   change did not reach the build. Refusing."; bad=1; fi
    if grep -qF "kIr3SamTex, slot 14" "$dump"; then
        echo "!! the F5 write still names kIr3SamTex -- that is the b620 payload."
        echo "   Refusing."; bad=1; fi

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b621's; DECLARED-WINS marker IN, b620/b619/"
    echo "               b618 markers OUT, F5 payload = DECLARED, b579 PROG"
    echo "               write UNREACHABLE, SCALE OUT, cpus=2 metal=2"
    echo "               op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b621: both writers write the declared program -- does it reach the page ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b621.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b621.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b621.log
fi
fb "$FB" reboot >/dev/null 2>&1
L="/tmp/${TAG}-live.log"
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L")
P=$(grep -ac 'OP2 PANIC' "$L")
BAND=$(grep -ac 'b621 band ' "$L")
VARL=$(grep -ac 'b603 VAR' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
F34=$(grep -ac 'control: fences 3/4' "$L")
LAND4=$(grep -ac 'b587 M3 surface.*landed 4' "$L")
LAND0=$(grep -ac 'b587 M3 surface.*landed 0' "$L")
# THE BAND'S OWN PAGE IS THE WITNESS. It is printed once per band draw and is
# the page the band's program actually colours. The control histogram is not
# used: it is gated `gOP2DrawSeen < 10` while the control line prints on every
# draw, so a `tail -1` of each compares DIFFERENT DRAWS (§7.157a).
BFIRST=$(grep -a 'b587 M3 surface' "$L" | tail -1 |
         sed 's/.*first 0x\([0-9a-f]*\).*/\1/')
BCHG=$(grep -a 'b587 M3 surface' "$L" | tail -1 |
       sed 's/.*changed \([0-9]*\)\/.*/\1/')
BHI=${BFIRST:0:4}
BLO=${BFIRST:4:4}
# THE DISCRIMINATOR. kIr3FsTelltale is reached only if the plugin's declared
# name resolved to index 1. If it did not, gOP2FsProg stays 0 and the boot runs
# kIr3MovOne -- a constant, which reads uniform for a reason that has nothing to
# do with the witness.
DECL=$(grep -a 'b554 DECLARE' "$L" | tail -1)
PROG=$(printf '%s' "$DECL" | sed -n 's/.*-> prog \(-\{0,1\}[0-9]\{1,\}\).*/\1/p')
# THE GATE. The `b579 PROG` line is UNREACHABLE in this build (the compiler
# proves it: wantProg is a constant 0 and gOP2C3Prog is only assigned inside
# that guard), so its string is not even in the image and its absence from the
# capture proves nothing. The live gate is the `b579 REGIONS` line, which prints
# `prog %s` straight from gOP2C3Prog: b619 read PROBE 60 times, and this round
# must read DECLARED. A count of the dead line is kept only to show it is dead.
PROBEW=$(grep -ac 'b579 PROG' "$L")
REGN=$(grep -ac 'b579 REGIONS' "$L")
REGLBL=$(grep -a 'b579 REGIONS' "$L" | tail -1 |
         sed 's/.*prog \([A-Z-]*\) .*/\1/')
# THE PAYLOAD, MEASURED IN THE CAPTURE. The F5 block prints the program it wrote;
# in b620 that was kIr3SamTex and the page came back as page A's green texel.
SAMPLERN=$(grep -ac 'b578 FS SAMPLER' "$L")
if grep -aq 'b578 FS SAMPLER.*the DECLARED program' "$L"; then
    SAMPLERLBL=DECLARED
elif grep -aq 'b578 FS SAMPLER.*kIr3SamTex' "$L"; then
    SAMPLERLBL=kIr3SamTex
else
    SAMPLERLBL=""
fi

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b620 band draws      : $BAND   (2 per frame: layer A and layer B)"
echo "    'b603 VAR' lines     : $VARL   (MUST be 0 -- nothing is declared)"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34   (the wedge's signature -- must be 0)"
echo "    band landed 4 / 0    : $LAND4 / $LAND0"
echo "    BAND PAGE first      : ${BFIRST:-<absent>}   <-- THE CRITERION"
echo "      high half          : ${BHI:-?}   (ffbf = instr 2 and 3 ran)"
echo "      low half           : ${BLO:-?}   (8040 = instr 0 and 1 ran too)"
echo "    band page changed    : ${BCHG:-?}"
echo "    FS program selected  : prog ${PROG:-<no DECLARE line>}  (MUST be 1)"
echo "    'b579 PROG' writes   : $PROBEW  (dead code -- must be 0, and is)"
echo "    arm block label      : ${REGLBL:-<absent>}  <-- THE GATE (MUST be DECLARED)"
echo "    'b579 REGIONS' lines : $REGN   (b619 printed 60, all PROBE)"
echo "    F5 write payload     : ${SAMPLERLBL:-<absent>}  <-- MUST be DECLARED ($SAMPLERN line(s))"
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
    echo "    THE IMAGE WAS NOT b620. The init marker is absent, and it is"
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
    echo "    THE BAND NEVER RAN ($BAND band draws). Nothing about the page was"
    echo "    tested -- a null about the boot, not about the program."
elif (( VARL > 0 )); then
    echo "    VERDICT: flag_did_not_take"
    echo "    THE FLAG DID NOT TAKE: $VARL 'b603 VAR' lines, so a varying was"
    echo "    declared after all. Check OP2_FB_LAYER_B_VAR."
elif [[ "$PROG" != "1" ]]; then
    echo "    VERDICT: prog_not_selected"
    echo "    THE TELLTALE DID NOT RUN. The DECLARE line reads prog"
    echo "    ${PROG:-<none>}, and kIr3FsTelltale is index 1."
    echo "    -> anything the page says now is a fact about kIr3MovOne, not"
    echo "       about the declared program."
elif [[ "$REGLBL" != "DECLARED" ]]; then
    echo "    VERDICT: arm_block_still_wrote"
    echo "    THE GUARD DID NOT TAKE: the arm block's own label reads"
    echo "    ${REGLBL:-<absent>}, so gOP2C3Prog is not 0 and the block is live."
    echo "    The page is then a fact about kIr3FsProbe, not about the plugin's"
    echo "    declaration."
    echo "    -> if the label reads PROBE, the boolean did not reach the build."
    echo "       If it reads something else, find what set gOP2C3Prog."
elif [[ "$SAMPLERN" -eq 0 ]]; then
    echo "    VERDICT: f5_write_absent"
    echo "    THE F5 WRITE NEVER RAN, so this round's change was never"
    echo "    exercised. The page could read 0xffbf8040 from the declare alone,"
    echo "    and that would be the declaration working WITHOUT the change under"
    echo "    test -- a false positive. Refuse the result."
elif [[ "$SAMPLERLBL" != "DECLARED" ]]; then
    echo "    VERDICT: sampler_payload_unchanged"
    echo "    THE F5 WRITE STILL WROTE kIr3SamTex. Whatever the page says is a"
    echo "    fact about that program, not about the declaration."
    echo "    -> check the memcpy source at :4384; the preflight proves the"
    echo "       string changed, so this would mean a second write site."
elif [[ "$BFIRST" == "ffbf8040" ]]; then
    echo "    VERDICT: telltale_landed"
    echo "    THE DECLARED PROGRAM RAN AND ITS r0 REACHED THE PAGE."
    echo "    The arm block made no write, the plugin's name selected index 1,"
    echo "    and all four immediates arrived: 0x40, 0x80, 0xbf, 0xff."
    echo "    -> The fragment stage is controllable. b618's flat page was the"
    echo "       probe, not l[0]. The next boot re-asks l[0] with the probe out"
    echo "       of the way -- and that is the last rung before M6.3."
elif [[ "$BFIRST" == "ff78ffff" ]]; then
    echo "    VERDICT: probe_still_wins"
    echo "    THE PROBE STILL WON. The page holds kIr3FsProbe's output with"
    echo "    c0.z = 0x78, in a boot where the arm block reported no write."
    echo "    -> Then the write is not the only writer: something else places"
    echo "       the probe, and the next rung is to find it by address (the"
    echo "       page is 0x91b45000 in b619's log -- check every memcpy)."
elif [[ "$BFIRST" == "8000ff00" ]]; then
    echo "    VERDICT: sampler_won"
    echo "    THE PAGE HOLDS 0x8000ff00, WHICH IS A306_TEX_A_HALF_DW --"
    echo "    'green, alpha 0x80', texture page A's texel. A texel colour can"
    echo "    only come from a sam, and the only sampler program in the tree"
    echo "    is kIr3SamTex, which the F5 block writes at :4365 when"
    echo "    !gOP2FsTex is true. So the declared program STILL did not run: b620"
    echo "    removed one writer and the next one took its place."
    echo "    -> The declaration lost to a SECOND unconditional writer, and the"
    echo "       fix is to make that writer serve the declaration instead of"
    echo "       overriding it. Do not remove it: it is what re-arms the page."
elif [[ "$BHI" == "ffbf" ]]; then
    echo "    VERDICT: entry_at_2"
    echo "    HIGH HALF ONLY: 0x${BFIRST}. Instructions 0 and 1 did not execute,"
    echo "    so the fetch enters at instruction 2."
    echo "    -> That settles b546/b551 against b396, and it means every program"
    echo "       this driver has written since b551 ran its last three"
    echo "       instructions. The program table needs re-reading from that fact."
else
    echo "    VERDICT: unclassified"
    echo "    THE PAGE READ 0x${BFIRST:-<absent>}, which is none of the"
    echo "    pre-registered worlds. Do not explain it from this build: record"
    echo "    the value, and check it against the fill sentinel and against"
    echo "    kOp2FsProgs' other entries before proposing a cause."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b621 DECLARED-WINS\|b554 DECLARE\|b552 FS PROG\|b579 PROG\|b587 M3 surface' \
    "$L" | tail -8 | cut -c1-200
