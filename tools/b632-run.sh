#!/bin/bash
#
# b632 -- M6.2: DOES THE TP DECODE THE DESCRIPTOR'S WIDTH, HEIGHT AND PITCH?
#
# WHY THIS BOOT AND NOT A SEVENTH VARYING VALUE
#
#   b631 closed the register axis of M6.1 by exhaustion (docs/11 7.173) and
#   7.175 parked the existence question. The ladder moves to the descriptor,
#   which is the gate for every real pixel: this driver has only ever sampled
#   a 16x16 RGBA8 page at pitch 64, and the client's surface is 1242x2208 at
#   pitch 5120.
#
#   "The sampler works" (b565) is NOT evidence that WIDTH, HEIGHT and PITCH are
#   decoded. A TP that ignored all three fields and hard-wired 16/16/64 would
#   have produced every texture result this project holds. That is the gap.
#
# THE CHANGE
#
#   Page C: 64x64 RGBA8 at pitch 256 (16 KB, four pages -- the first texture
#   in this driver bigger than one page), whose every texel encodes its own
#   coordinate: texel (x,y) = 0xff80yyxx. Byte 2 is a MARKER (0x80); no texel
#   of page A or page B carries 0x80 there, so a dword with byte2 == 0x80 can
#   only have come from page C.
#
#   The descriptor's WIDTH/HEIGHT/PITCH are derived from page C's defines and
#   PITCHALIGN with them (log2(256/16) = 4), so the page and its description
#   are one set of numbers. INDX stays 14 (b576/b577: a latched field is not a
#   lever) and only the table slot's content changes, to page C's address.
#
#   The FS for the band is kIr3SamTex, whose UV is c0.xy -- a constant per
#   draw, which is why this boot needs no varying and why M6.1 being parked
#   does not block it. Three probes cycle on successive band draws:
#
#     u = v = 0.15 -> 9.60  -> texel  9
#     u = v = 0.55 -> 35.20 -> texel 35
#     u = v = 0.85 -> 54.40 -> texel 54
#
#   None is a texel boundary, so the answer does not depend on which side of a
#   boundary the TP rounds to -- the ambiguity b565 had to design around.
#
# ONE PRECONDITION, NOT A VARIABLE
#
#   OP2_FB_LAYER_B_VAR goes 1 -> 0. With it at 1, layer B is the declaring
#   submission: it stalls at 3/4 and the ten draws after it read 0/4 (b631's
#   own result), so layer B's rows are never written and the pipe is wedged
#   for everything the texture question needs. This restores b614's
#   known-good configuration. It changes no register the texture path reads
#   and no program byte. The verdict CHECKS it (`var 1` must not appear)
#   rather than assuming it.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   Every family below is a distinct TRIPLE of dwords, so one field wrong is
#   a different fingerprint and not just a different colour.
#
#   descriptor_ok      the row dwords are drawn from
#                        {0xff800909, 0xff802323, 0xff803636}
#     -> WIDTH, HEIGHT and PITCH are decoded. The next boot points the same
#        descriptor at a real IOSurface (1242x2208, pitch 5120) and the
#        sampler is the read primitive for the client's frame.
#
#   width16            {0xff800202, 0xff800808, 0xff800d0d}
#     -> the fetch still computes the texel with W=H=16. The descriptor did not
#        reach the fetch, or the TP ignores the fields; PITCH is untested.
#
#   pitch64            {0xff800209, 0xff800823, 0xff800d36}
#     -> x is right and y is divided by four: the row stride is still 64. The
#        descriptor arrived; PITCH is the field that did not.
#
#   width16_pitch64    {0xff800002, 0xff800208, 0xff80030d}
#     -> neither arrived. That is the "the descriptor never reached the fetch"
#        answer, and it is page B's address in the table that is the suspect.
#
#   no_marker          the band is a colour with byte2 != 0x80 (0xffffffff,
#                      0x8000ff00, 0x00000000, the sentinel)
#     -> the fetch is NOT reading page C. Name the dword before concluding;
#        the `other first` line carries up to four of them with counts.
#
#   no_descriptor      no "b632 DESCRIPTOR page C" line
#     -> the boot never reached the texture setup. Absence of a colour is not
#        a null about the descriptor.
#
#   no_band            no row line carries a colour at all
#     -> the band never drew. Check the sentinel fill line before the sampler.
#
#   still_declaring    a band line prints var 1
#     -> the precondition failed: the varying is still on, the pipe is wedged,
#        and any colour read is layer A's alone. Refuse.
#
#   mixed              dwords from more than one family
#     -> record the distribution. Two families in one boot is a real finding
#        (the per-arm latch, docs/11 7.106) and not a failed test.
#
TAG="${1:-b632}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b632-b1.img"
MARK="b632 M6.2"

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
    local img="$1" bad=0 dump=/tmp/b632-preflight.strings
    local want_sha="50818427a5c3498a862eba0245d37e9ba7f221b687737c9ee6db228b465ab3b0"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b632)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        07c9ecd9*) echo "   that is b631 -- the VPC order move. Refusing." ;;
        5d34b69e*) echo "   that is b630 -- ldlv OFF 32. Refusing." ;;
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

    # --- THIS BUILD'S markers, present. ---
    if ! grep -qF "$MARK" "$dump"; then
        echo "!! no b632 init marker -- this is not b632."; bad=1; fi
    if ! grep -qF "b632 DESCRIPTOR page C 0x%08x %ux%u RGBA8 pitch %u" "$dump"; then
        echo "!! the descriptor line does not carry page/dims/pitch."; bad=1; fi
    if ! grep -qF "b632 BAND %ux%u probe %u uv" "$dump"; then
        echo "!! the band does not print its probe -- the coordinate under"
        echo "   test would be unreadable and a null unattributable."; bad=1; fi
    # --- THE PROGRAM WITNESS MUST BE IN THE FORMAT, NOT IN A COMMENT.
    #     An earlier version of this check grepped for the b632 note above
    #     kOp2FsProgs, which is a COMMENT: comments are not compiled and no
    #     image can ever satisfy it. The check was unsatisfiable, which is a
    #     check that always refuses -- and a check that always refuses is as
    #     useless as one that always passes.
    if ! grep -qF "prog %s op 0x%08x 0x%08x" "$dump"; then
        echo "!! the band line does not print the program's BYTES -- the" 
        echo "   sampler could not be told from the varying reader."; bad=1; fi
    # --- THE FIXED b584 LINE. If the old 7-conversion form is still in the
    #     image, this build is not the one that was audited. ---
    if ! grep -qF "byte1 predicts 0x%02x" "$dump"; then
        echo "!! the b584 line is still the broken 7-conversion form -- this"
        echo "   is not the build that was audited."; bad=1; fi
    if grep -qF "expect 0x%02x%02xffff" "$dump"; then
        echo "!! the old b584 format is still present."; bad=1; fi
    # --- THE DESCRIPTOR'S OWN NUMBERS MUST BE PAGE C's. (Checked above, with
    #     the marker: this build prints them from one expression.) ---
    # --- b631's markers are EXPECTED to still be here: b632 does not revert
    #     b631, it builds on it. An earlier version of this preflight refused
    #     an image that carried them, which would have refused every correct
    #     build. What separates the two is b632's own marker above, which b631
    #     does not have. ---
    if ! grep -qF "b631 VPC BLOCK at w=%u" "$dump"; then
        echo "!! b631's order witness is missing -- this tree is not the one"
        echo "   b631 left behind, so it is not b632's ancestor."; bad=1; fi

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b632's; DESCRIPTOR + BAND probe + program-"
    echo "               bytes witnesses IN, b584 line FIXED (6 args, 6"
    echo "               conversions), b631's order witness still present as"
    echo "               its ancestor's, cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b632: does the TP decode WIDTH, HEIGHT and PITCH? ==="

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
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b632.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b632.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b632.log
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1
fi

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L" 2>/dev/null || echo 0)
P=$(grep -ac 'OP2 PANIC' "$L")
DESCN=$(grep -ac 'b632 DESCRIPTOR page C' "$L")
BANDN=$(grep -ac 'b632 BAND ' "$L")
BAND=$(grep -ac 'b623 band ' "$L")
SETN=$(grep -ac 'b623 SET COMPLETE' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
F34=$(grep -ac 'control: fences 3/4, want' "$L")
F04=$(grep -ac 'control: fences 0/4, want' "$L")
NOSURF=$(grep -ac 'NO SURFACE VERDICT' "$L")
V1=$(grep -a 'b623 band ' "$L" | grep -ac 'var 1')
V0=$(grep -a 'b623 band ' "$L" | grep -ac 'var 0')
# --- WHICH PROGRAM THE BAND RAN, BY ITS FIRST TWO INSTRUCTION DWORDS. ---
#   kIr3SamTex   00000000 20244004   mov r1.x, c0.x
#   kIr3FsVarCol 02c00040 c7c20000   ldlv r0.xy, l[32]
PROG=$(grep -a 'b632 BAND ' "$L" | tail -1 \
       | sed -n 's/.*op 0x\([0-9a-f]\{8\}\) 0x\([0-9a-f]\{8\}\).*/\1 \2/p')

CHL=$(grep -a 'control into the driver' "$L" | tail -1)
CHG=$(printf '%s' "$CHL" | sed -n 's/.*changed \([0-9]\{1,\}\)\/\([0-9]\{1,\}\).*/\1/p')
CHT=$(printf '%s' "$CHL" | sed -n 's/.*changed \([0-9]\{1,\}\)\/\([0-9]\{1,\}\).*/\2/p')

# --- THE COLOUR, FROM TWO INDEPENDENT READERS ---
#   `b590 row N ... left 0x.. mid 0x.. right 0x..`  three columns of one row
#   `b590 other first 0x../n ...`                   up to four dwords, counted
# Both are the driver's own readback of the surface it drew, so neither is a
# screenshot and neither depends on the other.
#
# The sentinel and pure black are dropped by name: they are the "no draw" and
# "black" populations, and leaving them in the set would make every family
# match fail for a reason that is not the descriptor.
RAW=$( { grep -a 'b590 row ' "$L" | sed -n \
        's/.*left 0x\([0-9a-f]\{8\}\) mid 0x\([0-9a-f]\{8\}\) right 0x\([0-9a-f]\{8\}\).*/\1 \2 \3/p' \
        | tr ' ' '\n'
      grep -a 'b590 other first ' "$L" | sed -n \
        's/.*first \(.*\)/\1/p' | tr ' ' '\n' \
        | sed -n 's#^\([0-9a-f]\{8\}\)/.*#\1#p'
    } | grep -v '^a5a5a5a5$' | grep -v '^00000000$' | sort -u )

NDW=$(printf '%s\n' "$RAW" | grep -c '[0-9a-f]')
MARKED=$(printf '%s\n' "$RAW" | grep -c '^ff80')

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b632 DESCRIPTOR lines: $DESCN"
echo "    b632 BAND probe lines: $BANDN"
echo "    band program (bytes) : ${PROG:-<absent>}  (sampler is 00000000 20244004)"
echo "    b623 band draws      : $BAND   (var 0: $V0, var 1: $V1)"
echo "    b623 SET COMPLETE    : $SETN"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34   (want 0: the declaration is off)"
echo "    control fences 0/4   : $F04   (want 0)"
echo "    NO SURFACE VERDICT   : $NOSURF"
echo "    control page changed : ${CHG:-<absent>}/${CHT:-<absent>}"
echo "    distinct band dwords : $NDW  (of which carry byte2 == 0x80: $MARKED)"
if (( NDW > 0 )); then
    echo "    the dwords           : $(printf '%s ' $RAW)"
fi

# --- THE FAMILIES, AND THE SET COMPARISON ---
# A family matches only if EVERY observed dword is in it and EVERY member was
# observed. A subset match would let one lucky probe pass for three, which is
# the b602 trap: a criterion whose failure mode looks like its success.
FAM_OK="ff800909 ff802323 ff803636"
FAM_W16="ff800202 ff800808 ff800d0d"
FAM_P64="ff800209 ff800823 ff800d36"
FAM_BOTH="ff800002 ff800208 ff80030d"

set_eq() {   # $1 = observed (space separated), $2 = family
    local a b
    a=$(printf '%s\n' $1 | sort -u | tr '\n' ' ')
    b=$(printf '%s\n' $2 | sort -u | tr '\n' ' ')
    [[ "$a" == "$b" ]]
}

# Does the observed set contain ANY member of a family?
has_any() {  # $1 = observed, $2 = family
    local obs="$1" fam="$2" d

    for d in $fam; do
        printf '%s\n' $obs | grep -qx "$d" && return 0
    done
    return 1
}

FAMILY="none"
if (( NDW > 0 )); then
    if set_eq "$RAW" "$FAM_OK";   then FAMILY="ok";        fi
    if set_eq "$RAW" "$FAM_W16";  then FAMILY="width16";   fi
    if set_eq "$RAW" "$FAM_P64";  then FAMILY="pitch64";   fi
    if set_eq "$RAW" "$FAM_BOTH"; then FAMILY="both";      fi
    if [[ "$FAMILY" == "none" ]]; then
        # Not exactly one family. TWO DISTINCT ANSWERS live here and they must
        # not share a word:
        #
        #   several families present  -> MIXED. The same boot produced two
        #       different coordinates, which is a real finding about the
        #       per-arm latch (docs/11 7.106) and not a failed test.
        #   one family, some members  -> PARTIAL. One hypothesis explains what
        #       arrived; what did not arrive is a draw that did not sample.
        #
        # Counting families rather than matching patterns is what keeps the
        # two apart: the first version of this block tested "starts with ok_"
        # and called a mixed boot partial, which is the b602 trap -- a
        # criterion whose failure mode reads as a different success.
        NFAM=0
        has_any "$RAW" "$FAM_OK"   && NFAM=$((NFAM + 1))
        has_any "$RAW" "$FAM_W16"  && NFAM=$((NFAM + 1))
        has_any "$RAW" "$FAM_P64"  && NFAM=$((NFAM + 1))
        has_any "$RAW" "$FAM_BOTH" && NFAM=$((NFAM + 1))
        if   (( NFAM >= 2 )); then FAMILY="mixed"
        elif (( NFAM == 1 )); then FAMILY="partial"
        else                       FAMILY="unknown"
        fi
    fi
fi

echo "    family match         : $FAMILY"
echo
echo "=== reading it ==="
echo
if ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b632. The init marker is absent and it prints"
    echo "    unconditionally, so this is not a dead boot's silence."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. This build adds no call and removes none -- it adds one"
    echo "    allocation, one page fill, one table address and one program"
    echo "    pointer -- so a panic here names the 16 KB IOMallocContiguous or"
    echo "    the program table, and the log's last line is the only evidence."
elif (( V1 > 0 )); then
    echo "    VERDICT: still_declaring"
    echo "    THE PRECONDITION FAILED: $V1 band line(s) print var 1, so the"
    echo "    varying is still declared and the pipe is wedged. Any colour read"
    echo "    is layer A's alone. Refusing to read the descriptor through it."
elif [[ -n "$PROG" && "$PROG" != "00000000 20244004" ]]; then
    echo "    VERDICT: wrong_program"
    echo "    THE BAND DID NOT RUN THE SAMPLER: its first two instruction dwords"
    echo "    are ${PROG}, and kIr3SamTex's are 00000000 20244004. A colour"
    echo "    from another program is not a reading of the descriptor -- if it"
    echo "    is 02c00040 c7c20000 the band ran the VARYING reader, which has"
    echo "    no varying to read and would produce a flat dword that could be"
    echo "    mistaken for a wrong texture."
elif (( DESCN == 0 )); then
    echo "    VERDICT: no_descriptor"
    echo "    NO 'b632 DESCRIPTOR page C' LINE. The boot never reached the"
    echo "    texture setup, so there is no null about the descriptor here --"
    echo "    only an absence, and an absence is not a cause."
elif (( BANDN == 0 )); then
    echo "    VERDICT: no_band"
    echo "    NO BAND PROBE LINE. The band path never ran; check the sentinel"
    echo "    fill and the surface id before the sampler."
elif (( NDW == 0 )); then
    echo "    VERDICT: no_band"
    echo "    THE BAND PROBE RAN BUT NO ROW CARRIED A COLOUR -- every row is"
    echo "    the sentinel or black. The draw did not write; the sampler is not"
    echo "    the suspect yet."
elif (( MARKED == 0 )); then
    echo "    VERDICT: no_marker"
    echo "    THE FETCH IS NOT READING PAGE C: no observed dword carries 0x80"
    echo "    in byte 2. Observed: $(printf '0x%s ' $RAW)"
    echo "    -> page C is allocated (the DESCRIPTOR line printed its address),"
    echo "       so what failed is the address the table slot carries, or the"
    echo "       fetch that walks it. b573's INDX and b571/b572's base are the"
    echo "       two things that have refused to move before; do not re-test"
    echo "       them without a reason the log supplies."
elif [[ "$FAMILY" == "ok" ]]; then
    echo "    VERDICT: descriptor_ok"
    echo "    THE TP DECODES WIDTH, HEIGHT AND PITCH."
    echo "    All three probes landed on page C's own coordinates:"
    echo "      uv 0.15 -> texel (9,9)    0xff800909"
    echo "      uv 0.55 -> texel (35,35)  0xff802323"
    echo "      uv 0.85 -> texel (54,54)  0xff803636"
    echo "    observed: $(printf '0x%s ' $RAW)"
    echo "    -> 64x64 at pitch 256 is read correctly, which is the first"
    echo "       geometry this driver has sampled that is not 16x16/64. The"
    echo "       next boot points the SAME descriptor at a real IOSurface"
    echo "       (1242x2208, pitch 5120) and the sampler becomes the read"
    echo "       primitive for the client's frame -- M6.2's second half."
elif [[ "$FAMILY" == "width16" ]]; then
    echo "    VERDICT: width16"
    echo "    W AND H ARE STILL 16: every probe landed at the 16x16 coordinate"
    echo "    (2,2)/(8,8)/(13,13) while the PITCH arithmetic is consistent with"
    echo "    256 (a pitch-64 read would have divided y by four, and it did"
    echo "    not). So the descriptor reached the fetch with its PITCH but the"
    echo "    TP computed the texel with 16/16 -- the WIDTH and HEIGHT fields"
    echo "    are the two that did not arrive."
    echo "    -> Next: TEX_CONST_1 alone. Check the field positions against"
    echo "       a3xx.xml:1723-1725 (HEIGHT 0..13, WIDTH 14..27) before"
    echo "       spending a boot on a value."
elif [[ "$FAMILY" == "pitch64" ]]; then
    echo "    VERDICT: pitch64"
    echo "    X IS RIGHT AND Y IS DIVIDED BY FOUR: (9,2)/(35,8)/(54,13), which"
    echo "    is exactly the signature of a row stride of 64 bytes over a page"
    echo "    laid out at 256. So WIDTH and HEIGHT arrived and PITCH did not."
    echo "    -> Next: TEX_CONST_2.PITCH alone (bits 12..29, a3xx.xml:1731)."
    echo "       PITCHALIGN is already exonerated: fd3 never writes it."
elif [[ "$FAMILY" == "both" ]]; then
    echo "    VERDICT: width16_pitch64"
    echo "    NEITHER ARRIVED: (2,0)/(8,2)/(13,3) is 16x16 computed with a"
    echo "    64-byte stride. The fetch is behaving exactly as it did for page"
    echo "    A/B, which means the descriptor block it walks is not the block"
    echo "    this build wrote -- or page C's address did not reach the table."
    echo "    -> The suspect is the TABLE SLOT, not the fields: mb[0] is the"
    echo "       one address this build changed that the fields depend on."
elif [[ "$FAMILY" == "partial" ]]; then
    echo "    VERDICT: partial"
    echo "    SOME of one expected family appeared and not all:"
    echo "    observed $(printf '0x%s ' $RAW) vs expected 0xff800909 0xff802323"
    echo "    0xff803636. Two probes agreeing and one not is not a pitch error"
    echo "    -- a wrong pitch moves y for every probe. This is the shape of a"
    echo "    draw that did not sample (a rep whose program or constant block"
    echo "    did not arrive), so read the per-rep BAND lines before the pixels."
elif [[ "$FAMILY" == "unknown" ]]; then
    echo "    VERDICT: unknown_family"
    echo "    THE FETCH IS READING PAGE C (byte2 == 0x80) BUT NO PREDICTED"
    echo "    COORDINATE APPEARED. observed: $(printf '0x%s ' $RAW)"
    echo "    -> The marker says the page is page C; the coordinate says the"
    echo "       texel arithmetic is not any of the four hypotheses. Decode x"
    echo "       and y from the dword by hand before the next change: y = byte1,"
    echo "       x = byte0, and the ratio x/u and y/v gives the divisor the TP"
    echo "       actually used."
else
    echo "    VERDICT: mixed"
    echo "    MORE THAN ONE FAMILY IS PRESENT IN THE SAME BOOT."
    echo "    observed: $(printf '0x%s ' $RAW)"
    echo "    That is the per-arm latch (docs/11 7.106) appearing in the texture"
    echo "    state across draws: some draws computed the texel with one"
    echo "    descriptor and some with another. It is a real finding, not a"
    echo "    failed test -- record which probes produced which family (the"
    echo "    BAND lines name the probe, the rows follow them in order) before"
    echo "    changing anything."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b632 DESCRIPTOR page C\|b632 BAND \|b590 row \|b590 other first\|control into the driver\|control: fences 3/4, want\|NO SURFACE VERDICT' "$L" \
    | tail -10 | cut -c1-260
