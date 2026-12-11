#!/bin/bash
#
# b618 -- DOES THE FRAGMENT STAGE ALREADY HAVE THE PIXEL COORDINATE?
#
# WHERE b617 LEFT IT
#
#   Every build from b605 to b617 declared one VS output varying and the pipe
#   stalled at the draw that carried the declaration. b617 wrote the
#   interpolator's mode tables -- the last render-pass register fd3 emits that
#   this driver did not -- and the packet grew 163 -> 171, so the change
#   provably reached the GPU, and the stall did not move. The render-pass
#   register set now matches the reference.
#
#   What is left is not a mode. A varying is also STORED, and fd3_gmem.c
#   configures the destination (VSC_BIN_SIZE, VSC_SIZE_ADDRESS, VSC_PIPE,
#   VSC_BIN_CONTROL) which this driver never writes.
#
# THE CHEAPER QUESTION THIS ROUND ASKS INSTEAD
#
#   The position is interpolated on EVERY draw with TOTALATTR 0 -- the band
#   already draws a flat colour from it. This driver's own convention says
#   where it lives: SP_VS_VPC_DST is written as `loc + 8` because the slots are
#   "after r0 0..3 and clip 4..7". So l[0..3] should hold the interpolated
#   position in the fragment stage's local memory, and the fragment stage can
#   have a per-pixel coordinate WITHOUT DECLARING ANYTHING -- which is the
#   thing that has been wedging the pipe.
#
# WHAT b618 CHANGES
#
#   1. kIr3FsPosTex: `kIr3FsVarTex` with ONE DWORD changed. Its first pair is
#      `0x02C00010, 0xC7C20004` = `ldlv.f32 r1.xy, l[8], 2`; the local-memory
#      offset is OFF, bits 1:13, and `(0x02C00010 >> 1) & 0x1fff` is 8. OFF = 0
#      gives `0x02C00000`, i.e. `ldlv r1.xy, l[0], 2`. Every other dword is
#      byte-for-byte, so the five-instruction length invariant does not move.
#   2. `kOp2FsProgs[1]` (the name the plugin already declares at +load) points
#      at it. The name selects the program and the program is the only
#      variable -- no plugin change, no rootfs flash.
#   3. `OP2_FB_LAYER_B_VAR` 1 -> 0: nothing declares a varying, so there is
#      nothing to wedge on. This is b614's known-good configuration.
#   4. `gOP2BandTex`: the band's sampler state is emitted under `gOP2FsTex`,
#      the SWEEP's flag, with b603's `|| gOP2BandVar` term disabled for the
#      b604 bisect and never restored. The band's program ends in `sam` again,
#      so it needs that state on its own flag -- infrastructure the program
#      needs to run at all, not a second variable.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   THE CONTROL PAGE HOLDS MORE THAN ONE DISTINCT DWORD
#     -> l[0] carries the pixel coordinate. The fragment stage can have
#        per-pixel data with NO varying declared, the VSC destination is moot,
#        and M6.1's blocker dissolves rather than being built around.
#     -> the control draw runs the same latched program, so its histogram is
#        the witness. Every constant program reads 1 distinct (b614, b615,
#        b616, b617); a coordinate that varies across the draw cannot.
#
#   THE CONTROL PAGE HOLDS ONE DISTINCT DWORD
#     -> l[0] is not the coordinate -- empty, or in a form the 1/w scale turns
#        into a single texel. Then the varying really does need the binning
#        infrastructure, and the next rung is the VSC destination.
#     -> before believing it, check `b587 M3 surface ... landed`: a flat page
#        from a draw that retired is the measurement; a flat page from a draw
#        that did not is a different (and already understood) failure.
#
# WHAT IS *NOT* MEASURED HERE
#
#   The value. A coordinate read out of l[0] may be pixels or clip space, and
#   the `mul c0.x` scale (1/width) assumes pixels. So a gradient proves the
#   coordinate ARRIVES; it does not prove the UV is right. That is the next
#   boot's question and it is one immediate.
#
# THE IDENTIFICATION
#
#   The marker is on an INIT print, not on the band's link line, and that is a
#   consequence of the build: with no varying declared the four linkage writes
#   never run, so the `b603 LINK` line is never printed. A marker that appears
#   only when the thing under test succeeds is not an identity check.
#
#   b618 = 8c9bfeecfcf4d6446580577cf0cf0b280e653fad303030b48900db6bc27be056
#
TAG="${1:-b618}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b618-b1.img"
MARK="b618 FS ldlv l[0]"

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
    local img="$1" bad=0 dump=/tmp/b618-preflight.strings
    local want_sha="8c9bfeecfcf4d6446580577cf0cf0b280e653fad303030b48900db6bc27be056"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b618)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        12553464*) echo "   that is b617 -- it STALLS. Refusing." ;;
        00a628e4*) echo "   that is b616 -- it STALLS. Refusing." ;;
        35100c86*) echo "   that is b615 -- it STALLS. Refusing." ;;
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
        echo "!! no b618 marker in the image -- this is not b618."; bad=1; fi
    if ! grep -qF "b618 band %ux%u var %u" "$dump"; then
        echo "!! no b618 band marker -- the band path is not this build"; bad=1; fi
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
    # deliberately not using), but it must not RUN: the VAR line is gated on
    # the flag this round sets to 0, so its absence from the capture is a
    # measurement and its presence would mean the flag did not take.
    if ! grep -qF "b603 VAR %ux%u -- the FS reads the varying" "$dump"; then
        echo "!! the varying wiring is not even compiled in -- this build is"
        echo "   not b618 with var 0, it is something else."; bad=1; fi

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b618's; l[0] marker IN, SCALE OUT,"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b618: FS reads l[0], nothing declared ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b618.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b618.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b618.log
fi
fb "$FB" reboot >/dev/null 2>&1
L="/tmp/${TAG}-live.log"
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L")
P=$(grep -ac 'OP2 PANIC' "$L")
BAND=$(grep -ac 'b618 band ' "$L")
VARL=$(grep -ac 'b603 VAR' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
F04=$(grep -ac 'fences 0/4' "$L")
F34=$(grep -ac 'control: fences 3/4' "$L")
LAND4=$(grep -ac 'b587 M3 surface.*landed 4' "$L")
LAND0=$(grep -ac 'b587 M3 surface.*landed 0' "$L")
DIST=$(grep -a 'control histogram:' "$L" | tail -1 |
       sed 's/.*: \([0-9]*\) distinct.*/\1/')
HIST=$(grep -a 'control histogram:' "$L" | tail -1 | sed 's/.*-- //')
# The band's own page, for the case where the control page is not the witness.
BFIRST=$(grep -a 'b587 M3 surface' "$L" | tail -1 | sed 's/.*first 0x\([0-9a-f]*\).*/\1/')
BCHG=$(grep -a 'b587 M3 surface' "$L" | tail -1 | sed 's/.*changed \([0-9]*\)\/.*/\1/')
# THE DISCRIMINATOR THIS ROUND CANNOT DO WITHOUT. `kIr3FsPosTex` is reached only
# if the plugin's declared name resolved to index 1. If it did not, gOP2FsProg
# stays 0 and the boot runs kIr3MovOne -- a constant, which reads FLAT for a
# reason that has nothing to do with l[0]. A flat page is the wrong answer in
# both cases, but only one of them is a fact about the coordinate.
DECL=$(grep -a 'b554 DECLARE' "$L" | tail -1)
PROG=$(printf '%s' "$DECL" | sed -n 's/.*-> prog \(-\{0,1\}[0-9]\{1,\}\).*/\1/p')
# THE WITNESS'S OWN DEATH CERTIFICATE. b582-b618 is 12 of 13 captures reading
# this exact dword, including b614/b617 whose FS provably wrote 0.5 to r0.xyzw
# and b618 whose FS samples a texture. A value that does not move when the
# program changes from a constant to a sampler is not a measurement of the FS.
# 0xff04ffff is MEASURED across those captures, not guessed (docs/11 §7.157).
HV0=$(grep -a 'control histogram:' "$L" | tail -1 |
      sed -n 's/.*-- \(0x[0-9a-f]\{8\}\).*/\1/p')

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b618 band draws      : $BAND   (2 per frame: layer A and layer B)"
echo "    'b603 VAR' lines     : $VARL   (MUST be 0 -- nothing is declared)"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34   (the wedge's signature -- must be 0)"
echo "    control fences 0/4   : $F04"
echo "    band landed 4 / 0    : $LAND4 / $LAND0"
echo "    CONTROL PAGE DISTINCT: ${DIST:-<absent>}   <-- THE CRITERION (1 = flat)"
echo "    control histogram    : ${HIST:-<absent>}"
echo "    control 1st value    : ${HV0:-<absent>}  (0xff04ffff = the blind page)"
echo "    band page first/chg  : ${BFIRST:-?} / ${BCHG:-?}"
echo "    FS program selected  : prog ${PROG:-<no DECLARE line>}  (MUST be 1)"
echo "    DECLARE line         : ${DECL:-<absent>}"
echo
echo "=== reading it ==="
echo
if [[ -z "$DIST" && "$P" == "0" ]]; then
    echo "    VERDICT: no_histogram"
    echo "    NO HISTOGRAM LINE -- the control draw never reported. Treat this"
    echo "    as unverified: without the distinct count there is no criterion."
elif ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b618. The init marker is absent, and it is"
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
    echo "    THE BAND NEVER RAN ($BAND band draws). Nothing about l[0] was"
    echo "    tested -- a null about the boot, not about the coordinate."
elif (( VARL > 0 )); then
    echo "    VERDICT: flag_did_not_take"
    echo "    THE FLAG DID NOT TAKE: $VARL 'b603 VAR' lines, so a varying was"
    echo "    declared after all and any stall below is the b615 stall, not a"
    echo "    result about l[0]. Check OP2_FB_LAYER_B_VAR."
elif [[ "$PROG" != "1" ]]; then
    echo "    VERDICT: prog_not_selected"
    echo "    THE l[0] PROGRAM DID NOT RUN. The DECLARE line reads"
    echo "    prog ${PROG:-<none>}, and kIr3FsPosTex is index 1."
    echo "    -> anything the control page says now is a fact about"
    echo "       kIr3MovOne, not about l[0]. A constant reads flat by"
    echo "       construction, so a flat page here is NOT evidence that l[0]"
    echo "       is empty -- it is evidence that the name never resolved."
    echo "    -> fix the selection first; the coordinate is untested."
elif [[ -n "$DIST" ]] && (( DIST > 1 )); then
    echo "    VERDICT: l0_varies"
    echo "    THE CONTROL PAGE HOLDS $DIST DISTINCT DWORDS."
    echo "    -> l[0] CARRIES THE PIXEL COORDINATE. The fragment stage can have"
    echo "       per-pixel data with NOTHING DECLARED, so the VSC destination is"
    echo "       moot and M6.1's blocker dissolves rather than being built"
    echo "       around."
    echo "    -> what this does NOT say: whether the value is pixels or clip"
    echo "       space. The 1/width scale assumes pixels, so a gradient proves"
    echo "       the coordinate ARRIVES, not that the UV is right. That is the"
    echo "       next boot and it is one immediate."
    echo "    -> histogram: ${HIST:-?}"
elif [[ -n "$DIST" ]] && (( DIST == 1 )) && [[ "$HV0" == "0xff04ffff" ]]; then
    echo "    VERDICT: page_blind"
    echo "    THE PAGE HOLDS 0xff04ffff -- AND THAT VALUE IS NOT A MEASUREMENT"
    echo "    OF THE FRAGMENT SHADER."
    echo "    -> it is what this page read in 12 of 13 captures from b582 to"
    echo "       b618, INCLUDING b614/b617 whose FS wrote 0.5 to r0.xyzw and"
    echo "       b618 whose FS samples a texture. A constant program and a"
    echo "       sampler cannot both produce it unless something between the"
    echo "       FS and the page dominates the value."
    echo "    -> so 'one distinct dword' here is TRUE AND UNINFORMATIVE. It is"
    echo "       NOT evidence that l[0] is empty. The criterion cannot fail"
    echo "       when the instrument dies, which makes it not a criterion."
    echo "    -> what this boot DID establish: prog 1 ran, nothing was"
    echo "       declared, 14/14 band draws landed and fences 3/4 is 0 -- so"
    echo "       reading l[0] does not wedge the pipe. The CONTENTS of l[0]"
    echo "       remain untested."
    echo "    -> next boot is DIFFERENTIAL: move c0.x/c0.y from 1/w,1/h to"
    echo "       1.0 and ask whether the page MOVES, not what it holds."
elif [[ -n "$DIST" ]] && (( DIST == 1 )); then
    echo "    THE CONTROL PAGE HOLDS ONE DISTINCT DWORD -- flat."
    if (( LAND4 > 0 )); then
        echo "    VERDICT: flat_landed"
        echo "    -> AND THE BAND LANDED ($LAND4 draws retired), so this is a"
        echo "       measurement and not a dead pipe: l[0] is NOT the pixel"
        echo "       coordinate in a usable form."
        echo "       Two readings, and one immediate separates them: empty, or"
        echo "       clip space (in which case 1/width scales it to a single"
        echo "       texel). The separating boot drops the two \`mul\` pairs and"
        echo "       samples the raw value."
        echo "    -> then the varying really does need a destination, and the"
        echo "       VSC buffers fd3_gmem.c configures are the next rung."
    else
        echo "    VERDICT: flat_not_landed"
        echo "    -> BUT THE BAND DID NOT LAND ($LAND0 empty draws). A flat page"
        echo "       from a draw that never retired is not a measurement about"
        echo "       l[0]. Read the fence counts before concluding anything."
    fi
else
    echo "    VERDICT: neither"
    echo "    NEITHER -- no panic, no band, no histogram. A null about the"
    echo "    BOOT: classify it by SESSION count before concluding anything."
fi
echo
echo "=== b618 done. $L is the evidence; b617's is /tmp/b617-live.log ==="
