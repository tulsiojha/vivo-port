#!/bin/bash
#
# b633 -- M6.2b: IS THE ROW STRIDE `PITCH`, OR IS IT `4 x WIDTH`?
#
# WHY THIS BOOT AND NOT A REAL SURFACE YET
#
#   b632 sampled 64x64 RGBA8 at pitch 256 and reported that the TP decodes
#   WIDTH, HEIGHT and PITCH. The first two are established. The third is not,
#   and the objection is arithmetic (docs/11 7.178):
#
#     b632      WIDTH 64, PITCH 256      256 == 64 x 4
#     page A/B  WIDTH 16, PITCH  64       64 == 16 x 4
#
#   Every texture this driver has ever sampled has PITCH == WIDTH x 4, so a TP
#   that ignores TEX_CONST_2.PITCH and computes its stride as WIDTH x 4 would
#   have produced EVERY result in this project, b632's included. The "pitch 64"
#   family b632 excluded is page A's legacy constant, not 4 x WIDTH.
#
#   A field whose only measured value coincides with a value derivable from
#   another field has not been measured. That is the whole of this boot.
#
# THE CHANGE
#
#   Page C becomes 64x4 RGBA8 at PITCH 5120 -- the client's own bytesPerRow,
#   from its create line `1242x2208 bpe 4 bpr 5120`. 5120 != 64 x 4, so the two
#   hypotheses predict different addresses. WIDTH stays 64 so x is comparable
#   with b632's; HEIGHT drops to 4 for a BUDGET reason only (64 rows at this
#   pitch is 320 KB, 4 rows is 20 KB) and height is already established.
#
#   PITCHALIGN goes 4 -> 0. The field is log2(pitchalign/16) and
#   log2(5120/16) = 8.32 is not an integer, so it CANNOT express this pitch;
#   its doc calls it a "minimum pitch (for mipmap levels)" and this descriptor
#   has MIPLVLS 0, so no level exists for it to clamp. fd3's visible
#   TEX_CONST_1 emission omits the field entirely. b632 derived 4 from its
#   pitch and so never tested 0; this boot carries 0 and measures it.
#
# THE PADDING IS THE INSTRUMENT
#
#   Real texels occupy only the first 256 bytes of each 5120-byte row. The
#   other 4864 bytes carry a dword that NAMES ITS OWN BYTE OFFSET:
#
#     pad at byte o = 0xff810000 | ((o >> 2) & 0xffff)
#
#   so a wrong stride does not read as "wrong", it reads as the offset the TP
#   actually computed. 0xff8100a3 is offset 652, which is 2*256 + 35*4, which
#   is stride 256. The hypothesis is recovered from the dword.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   Every row below was produced by SIMULATING the page -- building the 20480
#   byte buffer exactly as op2_c3_tex_fill_c writes it and reading it at each
#   hypothesis's address -- not by hand. The first hand version had two of the
#   eight dwords wrong.
#
#   probe   uv     texel    stride 5120   stride 256     stride 4096    stride 64
#     1    0.15    (9,0)    0xff800009    0xff800009     0xff800009    0xff800009
#     2    0.55   (35,2)    0xff800223    0xff8100a3     0xff810823    0xff810043
#     3    0.85   (54,3)    0xff800336    0xff8100f6     0xff810c36    0xff810066
#
#   PROBE 1 IS BYTE 36 UNDER EVERY HYPOTHESIS. It is the control: if it does not
#   read 0xff800009 the fetch is broken in a way no pitch reading can describe,
#   and the verdict says so instead of reporting a family.
#
#   pitch_5120         the stride is TEX_CONST_2.PITCH. PITCH is decoded, the
#                      descriptor is fully understood, and the next boot points
#                      it at the client's real surface.
#   width4             the stride is WIDTH x 4. PITCH is NOT decoded -- and it
#                      was never decoded, in any boot this project has run. The
#                      field is inert on this part, or written somewhere else.
#   pitchalign4096     the stride is 16 << PITCHALIGN with PITCHALIGN 8, i.e.
#                      the TP rounds the pitch UP to a power-of-two multiple of
#                      16 rather than using it. That would make 5120
#                      unexpressible and the client's surface need a copy.
#   stride64           the stride is page A's. The descriptor did not arrive at
#                      the fetch at all, and no field reading is available.
#
# THE CRITERION IS THE ATTRIBUTION, NOT THE SET (docs/11 7.177)
#
#   b632's verdict matched the SET of three dwords and passed -- but a set match
#   cannot tell the right three values from the right three values IN THE WRONG
#   ORDER, and a swapped order is exactly the per-arm latch's signature
#   (docs/11 7.106). Its result was right (checked by hand, 56/56) but its
#   VERDICT would have called a swap a pass. This one does not:
#
#   Every row line is checked against the prediction of ITS OWN BAND LINE. The
#   pairing is geometric, not positional: layer A draws 1242x512, layer B draws
#   1242x256 second and covers the top 256 rows, so row r < 256 carries layer
#   B's probe and row r >= 256 carries layer A's. A latched or reordered
#   mapping therefore FAILS rather than matching a set.
#
#   If the pairing cannot be built at all, the verdict is `unattributable` and
#   refuses. A criterion that cannot be evaluated must not pass.
#
TAG="${1:-b633}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
# The packaged artifact itself, not a copy: a copy is a second thing that can
# drift from what the sha256 gate checks.
IMG="out/vivo-xnu-b2.img"
MARK="b633 M6.2b PITCHSEP"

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
    local img="$1" bad=0 dump=/tmp/b633-preflight.strings
    local want_sha="4ccb10a9cf92d30c2bb7b46aac34c37d065216814612a9f4f5772d56ac371f6f"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b633)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        50818427*) echo "   that is b632 -- 64x64 at pitch 256. Refusing." ;;
        07c9ecd9*) echo "   that is b631 -- the VPC order move. Refusing." ;;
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
        echo "!! no b633 init marker -- this is not b633."; bad=1; fi
    if ! grep -qF "b633 DESCRIPTOR page C 0x%08x %ux%u RGBA8 pitch %u" "$dump"; then
        echo "!! the descriptor line does not carry page/dims/pitch."; bad=1; fi
    if ! grep -qF "b633 BAND %ux%u probe %u uv" "$dump"; then
        echo "!! the band does not print its probe -- the coordinate under"
        echo "   test would be unreadable and a null unattributable."; bad=1; fi
    # --- THE PROGRAM WITNESS MUST BE IN THE FORMAT, NOT IN A COMMENT.
    #     An earlier b632 preflight grepped a COMMENT, which is not compiled
    #     and can never be satisfied: a check that always refuses is as useless
    #     as one that always passes.
    if ! grep -qF "prog %s op 0x%08x 0x%08x" "$dump"; then
        echo "!! the band line does not print the program's BYTES -- the"
        echo "   sampler could not be told from the varying reader."; bad=1; fi
    # --- THE PREDICTION FAMILIES MUST BE IN THE IMAGE. If the descriptor line
    #     cannot name the three strides, the log cannot pre-register what this
    #     boot expects and the runner would be the only record. ---
    if ! grep -qF "stride 5120 (PITCH) ->" "$dump"; then
        echo "!! the descriptor line does not pre-register the families."; bad=1; fi
    # --- THE FIXED b584 LINE (7 conversions, 6 arguments before b632). ---
    if ! grep -qF "byte1 predicts 0x%02x" "$dump"; then
        echo "!! the b584 line is still the broken 7-conversion form -- this"
        echo "   is not the build that was audited."; bad=1; fi
    if grep -qF "expect 0x%02x%02xffff" "$dump"; then
        echo "!! the old b584 format is still present."; bad=1; fi
    # --- THE PREVIOUS BUILD'S DESCRIPTOR LINE MUST BE GONE. b633 renames it,
    #     so if b632's is still here the kernel in this image is not the one
    #     that was built -- the trap b631 paid for when mkimages packaged a
    #     PREBUILT kernel and reproduced b630's exact sha256. ---
    if grep -qF "b632 DESCRIPTOR page C" "$dump"; then
        echo "!! b632's descriptor line is still in the image -- this package"
        echo "   carries a stale kernel. Refusing."; bad=1; fi
    # --- b631's markers are EXPECTED to still be here: b633 builds on it. ---
    if ! grep -qF "b631 VPC BLOCK at w=%u" "$dump"; then
        echo "!! b631's order witness is missing -- this tree is not the one"
        echo "   b631 left behind, so it is not b633's ancestor."; bad=1; fi

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b633's; PITCHSEP marker + DESCRIPTOR +"
    echo "               BAND probe + program-bytes witnesses IN, stride"
    echo "               families pre-registered, b632's descriptor line GONE"
    echo "               (no stale kernel), b631's witness present, cpus=2"
    echo "               metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b633: is the row stride PITCH, or 4 x WIDTH? ==="

L="/tmp/${TAG}-live.log"
if [[ "${PREFLIGHT_ONLY:-0}" == "1" ]]; then
    # Preflight and stop. Without this, checking an image while the phone
    # happens to be in fastboot FLASHES it and captures 0 seconds.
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
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b633.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b633.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b633.log
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1
fi

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L" 2>/dev/null || echo 0)
# --- AN EMPTY CAPTURE IS NOT A WRONG IMAGE (b633, first run).
#
# The first b633 flash captured 0 bytes -- the phone did not enumerate after the
# reboot -- and the harness reported `wrong_image`, because the identity marker
# was absent from an EMPTY log. That is the trap RULES.md names: "wrong image"
# and "the boot never got there" were the same word, and the second one is what
# had actually happened.
#
# A capture has to carry something before its contents can be a claim about the
# image, so this is checked FIRST and refuses on its own token.
CAPTURE_MIN=64
# NOT `grep -c ... || echo 0`. `grep -c` prints "0" AND exits 1 when there are no
# matches, so the fallback fires on the ordinary no-panic path and P becomes
# "0\n0". `(( P > 0 ))` is then a syntax error, which returns non-zero and makes
# the branch fall through -- so a panicking boot would have been reported as
# whatever the next branch said. It never bit because P should be 0 there, but
# the branch was skipped for the wrong reason and the harness printed an error.
# A command substitution's EXIT STATUS is part of its VALUE.
P=$(grep -ac 'OP2 PANIC' "$L" 2>/dev/null); P=${P:-0}
DESCN=$(grep -ac 'b633 DESCRIPTOR page C' "$L")
BANDN=$(grep -ac 'b633 BAND ' "$L")
BAND=$(grep -ac 'b623 band ' "$L")
RET=$(grep -ac 'all three tail packets returned' "$L")
F34=$(grep -ac 'control: fences 3/4, want' "$L")
F04=$(grep -ac 'control: fences 0/4, want' "$L")
NOSURF=$(grep -ac 'NO SURFACE VERDICT' "$L")
V1=$(grep -a 'b623 band ' "$L" | grep -ac 'var 1')
V0=$(grep -a 'b623 band ' "$L" | grep -ac 'var 0')
# --- WHICH PROGRAM THE BAND RAN, BY ITS FIRST TWO INSTRUCTION DWORDS. ---
#   kIr3SamTex   00000000 20244004   mov r1.x, c0.x
#   kIr3FsVarCol 02c00040 c7c20000   ldlv r0.xy, l[32]
PROG=$(grep -a 'b633 BAND ' "$L" | tail -1 \
       | sed -n 's/.*op 0x\([0-9a-f]\{8\}\) 0x\([0-9a-f]\{8\}\).*/\1 \2/p')

CHL=$(grep -a 'control into the driver' "$L" | tail -1)
CHG=$(printf '%s' "$CHL" | sed -n 's/.*changed \([0-9]\{1,\}\)\/\([0-9]\{1,\}\).*/\1/p')

# =====================================================================
# THE ATTRIBUTION -- THE CRITERION, NOT A SUMMARY OF IT.
#
# Every row line is compared against the prediction printed by ITS OWN band
# draw. The pairing is geometric: the two band draws of a rep differ in height
# (512 and 256), the shorter one is issued second and covers the top rows, so
# row r < min(h) belongs to the shorter draw and row r >= min(h) to the taller.
#
# Output:
#   ATTR total=<n> ok=<n> bad=<n> thr=<h>
#   OBS  <probe> <dword>        one per correct row, keyed by ITS OWN probe
#   BAD  probe=<p> want=<d> got=<l>/<m>/<r> row=<r>
#
# A row whose three dwords are not all its own prediction is BAD. A boot that
# cannot be paired at all yields total=0 and the verdict refuses.
# =====================================================================
ATTR_OUT=$(awk '
/ b633 BAND / {
    # ... 1242x512 probe 1 uv 0x.. ... predict texel (9,0) -> 0xff800009
    if (match($0, /b633 BAND [0-9]+x[0-9]+/)) {
        seg = substr($0, RSTART, RLENGTH); n = split(seg, a, "x"); h = a[n] + 0
    } else h = -1
    p = -1
    if (match($0, /probe [0-9]+/)) p = substr($0, RSTART + 6, RLENGTH - 6) + 0
    d = ""
    if (match($0, /-> 0x[0-9a-f]+/)) d = substr($0, RSTART + 3, RLENGTH - 3)
    if (nh == 0) { h1 = h; p1 = p; d1 = d; nh = 1 }
    else if (nh == 1 && h != h1) { h2 = h; p2 = p; d2 = d; nh = 2 }
    else if (nh == 2) {
        # a second rep: keep the two most recent, in order
        h1 = h2; p1 = p2; d1 = d2; h2 = h; p2 = p; d2 = d
    }
    next
}
/ b590 row / {
    if (nh < 2) next
    r = -1
    if (match($0, /b590 row [0-9]+/)) {
        seg = substr($0, RSTART, RLENGTH); split(seg, b, " "); r = b[3] + 0
    }
    if (r < 0) next
    # The SHORTER submission is issued second and covers the top rows, so
    # r < thr carries the shorter probe and r >= thr the taller probe.
    # Naming them short/tall rather than first/second keeps the two apart: an
    # earlier version bound the variable it used for r < thr to the TALLER
    # draw and inverted the whole mapping, which the good fixture caught.
    # NOTE: no apostrophes in these comments. The awk program is a single
    # quoted shell string, so one apostrophe ends it mid-program and awk then
    # sees a truncated script -- which fails as an empty result, not an error
    # in the log. It cost one debugging round here; it is not worth a second.
    if (h1 < h2) { thr = h1; shp = p1; shd = d1; tlp = p2; tld = d2 }
    else         { thr = h2; shp = p2; shd = d2; tlp = p1; tld = d1 }
    if (r < thr) { ep = shp; ed = shd } else { ep = tlp; ed = tld }
    l = m = rr = ""
    if (match($0, /left 0x[0-9a-f]+/))  l  = substr($0, RSTART + 5, RLENGTH - 5)
    if (match($0, /mid 0x[0-9a-f]+/))   m  = substr($0, RSTART + 4, RLENGTH - 4)
    if (match($0, /right 0x[0-9a-f]+/)) rr = substr($0, RSTART + 6, RLENGTH - 6)
    total++
    if (ed != "" && l == ed && m == ed && rr == ed) {
        ok++
        print "OBS " ep " " ed
    } else {
        bad++
        print "BAD probe=" ep " want=" ed " got=" l "/" m "/" rr " row=" r
    }
    next
}
END { printf "ATTR total=%d ok=%d bad=%d thr=%s\n", total, ok, bad, (nh==2?thr:"-") }
' "$L")

ATTR=$(printf '%s\n' "$ATTR_OUT" | grep '^ATTR ' | tail -1)
A_TOT=$(printf '%s' "$ATTR" | sed -n 's/.*total=\([0-9]*\).*/\1/p')
A_OK=$(printf '%s'  "$ATTR" | sed -n 's/.*ok=\([0-9]*\).*/\1/p')
A_BAD=$(printf '%s' "$ATTR" | sed -n 's/.*bad=\([0-9]*\).*/\1/p')
A_TOT=${A_TOT:-0}; A_OK=${A_OK:-0}; A_BAD=${A_BAD:-0}

# The observed dword for each probe, but ONLY if that probe is consistent. A
# probe that produced two different dwords across reps is `mixed` -- the
# per-arm latch -- and must not be resolved to either.
PROBE_OUT=$(printf '%s\n' "$ATTR_OUT" | awk '
/^OBS / { n[$2]++; d[$2, n[$2]] = $3; next }
END {
    for (p = 1; p <= 99; p++) {
        if (!n[p]) continue
        same = 1
        for (i = 2; i <= n[p]; i++) if (d[p, i] != d[p, 1]) same = 0
        if (same) printf "PROBE %d %s n=%d\n", p, d[p, 1], n[p]
        else      printf "PROBE %d MIXED n=%d\n", p, n[p]
    }
}')

P1=$(printf '%s\n' "$PROBE_OUT" | awk '$1=="PROBE" && $2==1 {print $3}')
P2=$(printf '%s\n' "$PROBE_OUT" | awk '$1=="PROBE" && $2==2 {print $3}')
P3=$(printf '%s\n' "$PROBE_OUT" | awk '$1=="PROBE" && $2==3 {print $3}')
PMIX=$(printf '%s\n' "$PROBE_OUT" | grep -c 'MIXED')

# Any dword at all, for the no-marker branch: both the texel marker (0x80) and
# the padding marker (0x81) come from page C, so the test is "byte2 in {80,81}".
RAW=$( { grep -a 'b590 row ' "$L" | sed -n \
        's/.*left 0x\([0-9a-f]\{8\}\) mid 0x\([0-9a-f]\{8\}\) right 0x\([0-9a-f]\{8\}\).*/\1 \2 \3/p' \
        | tr ' ' '\n'
      grep -a 'b590 other first ' "$L" | sed -n \
        's/.*first \(.*\)/\1/p' | tr ' ' '\n' \
        | sed -n 's#^\([0-9a-f]\{8\}\)/.*#\1#p'
    } | grep -v '^a5a5a5a5$' | grep -v '^00000000$' | sort -u )
NDW=$(printf '%s\n' "$RAW" | grep -c '[0-9a-f]')
MARKED=$(printf '%s\n' "$RAW" | grep -c '^ff8[01]')
TEXELS=$(printf '%s\n' "$RAW" | grep -c '^ff80')
PADDED=$(printf '%s\n' "$RAW" | grep -c '^ff81')

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b633 DESCRIPTOR lines: $DESCN"
echo "    b633 BAND probe lines: $BANDN"
echo "    band program (bytes) : ${PROG:-<absent>}  (sampler is 00000000 20244004)"
echo "    b623 band draws      : $BAND   (var 0: $V0, var 1: $V1)"
echo "    control retires      : $RET"
echo "    control fences 3/4   : $F34   (want 0: the declaration is off)"
echo "    control fences 0/4   : $F04   (want 0)"
echo "    NO SURFACE VERDICT   : $NOSURF"
echo "    control page changed : ${CHG:-<absent>}"
echo "    ATTRIBUTION          : $A_OK of $A_TOT rows matched their OWN probe"
echo "                           ($A_BAD wrong, layer split at row $(printf '%s' "$ATTR" | sed -n 's/.*thr=\(.*\)/\1/p'))"
echo "    per-probe            : $(printf '%s ' $PROBE_OUT | sed 's/PROBE //g')"
echo "    distinct dwords      : $NDW  (texel-marked 0x80: $TEXELS, padding 0x81: $PADDED)"
if (( NDW > 0 )); then
    echo "    the dwords           : $(printf '%s ' $RAW)"
fi
if (( A_BAD > 0 )); then
    echo "    the bad rows         :"
    printf '%s\n' "$ATTR_OUT" | grep '^BAD ' | head -6 | sed 's/^/      /'
fi

echo
echo "=== reading it ==="
echo
if (( SZ < CAPTURE_MIN )); then
    echo "    VERDICT: no_capture"
    echo "    THE CAPTURE IS EMPTY ($SZ bytes), so it carries no statement about"
    echo "    the image at all. This is NOT 'wrong_image': the identity marker is"
    echo "    absent because NOTHING was read, not because the build is wrong."
    echo "    -> The phone did not enumerate after the reboot. Check, in order:"
    echo "       is it powered and does it appear in \`fastboot devices\` or as"
    echo "       /dev/cu.usbmodem*; is the cable seated; did it hard-reset. The"
    echo "       flash itself succeeded (see the flash log), so the image is on"
    echo "       the device -- this is a capture-path failure, not a write one."
elif ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b633. The init marker is absent and it prints"
    echo "    unconditionally, so this is not a dead boot's silence."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. This build adds no call and removes none -- it changes"
    echo "    four constants, one page fill and one guard -- so a panic here"
    echo "    names the 20 KB IOMallocContiguous or the fill, and the log's"
    echo "    last line is the only evidence."
elif (( V1 > 0 )); then
    echo "    VERDICT: still_declaring"
    echo "    THE PRECONDITION FAILED: $V1 band line(s) print var 1, so the"
    echo "    varying is still declared and the pipe is wedged. Any colour read"
    echo "    is layer A's alone. Refusing to read the pitch through it."
elif [[ -n "$PROG" && "$PROG" != "00000000 20244004" ]]; then
    echo "    VERDICT: wrong_program"
    echo "    THE BAND DID NOT RUN THE SAMPLER: its first two instruction dwords"
    echo "    are ${PROG}, and kIr3SamTex's are 00000000 20244004. A colour"
    echo "    from another program is not a reading of the descriptor."
elif (( DESCN == 0 )); then
    echo "    VERDICT: no_descriptor"
    echo "    NO 'b633 DESCRIPTOR page C' LINE. The boot never reached the"
    echo "    texture setup, so there is no null about the pitch here -- only"
    echo "    an absence, and an absence is not a cause."
elif (( BANDN == 0 )); then
    echo "    VERDICT: no_band"
    echo "    NO BAND PROBE LINE. The band path never ran; check the sentinel"
    echo "    fill and the surface id before the sampler."
elif (( NDW == 0 )); then
    echo "    VERDICT: no_band"
    echo "    THE BAND PROBE RAN BUT NO ROW CARRIED A COLOUR -- every row is"
    echo "    the sentinel or black. The draw did not write."
elif (( MARKED == 0 )); then
    echo "    VERDICT: no_marker"
    echo "    THE FETCH IS NOT READING PAGE C: no observed dword carries 0x80"
    echo "    or 0x81 in byte 2. Observed: $(printf '0x%s ' $RAW)"
    echo "    -> page C was allocated (the DESCRIPTOR line printed its"
    echo "       address), so what failed is the address the table slot carries"
    echo "       or the fetch that walks it."
elif (( A_TOT == 0 )); then
    echo "    VERDICT: unattributable"
    echo "    THE ROWS COULD NOT BE PAIRED WITH THEIR OWN BAND DRAW, so the"
    echo "    criterion this runner exists for cannot be evaluated. Observed"
    echo "    $(printf '0x%s ' $RAW) with $BANDN band lines and no usable"
    echo "    row/height pairing."
    echo "    -> This is a REFUSAL, not a null. The geometric pairing assumes"
    echo "       the two submissions differ in height and the shorter covers"
    echo "       the top rows; if that stopped being true, the attribution"
    echo "       must be rebuilt before the pitch is read."
elif (( PMIX > 0 )) || (( A_BAD > 0 )); then
    echo "    VERDICT: mixed"
    echo "    THE MAPPING IS NOT THE IDENTITY: $A_BAD of $A_TOT rows carry a"
    echo "    dword other than their own probe's prediction, or a probe"
    echo "    produced two dwords across reps."
    echo "    per-probe: $(printf '%s ' $PROBE_OUT | sed 's/PROBE //g')"
    echo "    -> That is the per-arm latch (docs/11 7.106) in the texture"
    echo "       state: some draws computed with one descriptor and some with"
    echo "       another. A SET match would have called this a pass, which is"
    echo "       exactly why this runner checks attribution."
elif [[ "$P1" != "0xff800009" ]]; then
    echo "    VERDICT: control_failed"
    echo "    PROBE 1 DID NOT READ ITS CONTROL VALUE. It is texel (9,0), which"
    echo "    is byte 36 under EVERY stride hypothesis, so it cannot fail for a"
    echo "    pitch reason. Got ${P1:-<nothing>}, want 0xff800009."
    echo "    -> Nothing in this boot is a statement about PITCH. Read the"
    echo "       page-C fill and the descriptor's WIDTH/HEIGHT first."
elif [[ "$P2" == "0xff800223" && "$P3" == "0xff800336" ]]; then
    echo "    VERDICT: pitch_5120"
    echo "    THE ROW STRIDE IS TEX_CONST_2.PITCH, AND IT IS NOW SEPARATED."
    echo "    probe 1 -> ${P1}   texel (9,0)  control, stride-independent"
    echo "    probe 2 -> ${P2}   texel (35,2) offset 10380 = 2*5120 + 35*4"
    echo "    probe 3 -> ${P3}   texel (54,3) offset 15576 = 3*5120 + 54*4"
    echo "    -> A stride of 4 x WIDTH (256) would have read padding and"
    echo "       reported 0xff8100a3 / 0xff8100f6. It did not. So the field is"
    echo "       decoded, PITCHALIGN 0 is harmless for a single-level LINEAR"
    echo "       texture at a non-power-of-two pitch, and the descriptor is"
    echo "       fully understood at the client's own stride."
    echo "    -> Next: point mb[0] at the client's real surface (1242x2208 at"
    echo "       pitch 5120, WIDTH 1242, HEIGHT 2208) and the sampler becomes"
    echo "       the read primitive for the client's frame."
elif [[ "$P2" == "0xff8100a3" && "$P3" == "0xff8100f6" ]]; then
    echo "    VERDICT: width4"
    echo "    THE ROW STRIDE IS 4 x WIDTH. PITCH IS NOT DECODED."
    echo "    probe 2 -> ${P2}  padding, offset 652  = 2*256 + 35*4"
    echo "    probe 3 -> ${P3}  padding, offset 984  = 3*256 + 54*4"
    echo "    -> The TP ignored TEX_CONST_2.PITCH and used 64*4. That means"
    echo "       PITCH has NEVER been decoded in this project -- b632's 256 was"
    echo "       also 64*4 -- and the client's 5120-byte surface would be read"
    echo "       as 4968-byte rows, i.e. sheared. The surface must be copied"
    echo "       to a tight pitch, or PITCH must be found elsewhere."
    echo "    -> Do NOT conclude the field is absent from the XML: check"
    echo "       a3xx.xml:1733 (bits 12..29) and whether the descriptor block"
    echo "       this build loads is the one the TP reads."
elif [[ "$P2" == "0xff810823" && "$P3" == "0xff810c36" ]]; then
    echo "    VERDICT: pitchalign4096"
    echo "    THE STRIDE IS 4096 = 16 << 8, i.e. PITCHALIGN governs it."
    echo "    probe 2 -> ${P2}  offset 8332  = 2*4096 + 35*4"
    echo "    probe 3 -> ${P3}  offset 12504 = 3*4096 + 54*4"
    echo "    -> The TP does not use PITCH directly; it rounds the pitch by"
    echo "       PITCHALIGN. With 5120 inexpressible as log2(p/16), the"
    echo "       client's surface cannot be described by this field pair and a"
    echo "       copy to a power-of-two-multiple pitch is the cheap path."
    echo "    -> Note this family only arises if PITCHALIGN 0 is interpreted as"
    echo "       a default rather than as 'no minimum' -- which would be a"
    echo "       finding about the field's ENCODING, not its arithmetic."
elif [[ "$P2" == "0xff810043" && "$P3" == "0xff810066" ]]; then
    echo "    VERDICT: stride64"
    echo "    THE STRIDE IS PAGE A's 64 BYTES. The descriptor did not arrive."
    echo "    probe 2 -> ${P2}  offset 268 = 2*64 + 35*4"
    echo "    probe 3 -> ${P3}  offset 408 = 3*64 + 54*4"
    echo "    -> WIDTH, HEIGHT and PITCH all failed together, which is the"
    echo "       signature of the descriptor BLOCK not reaching the fetch, not"
    echo "       of three fields failing. Check mb[0] and the load first."
else
    echo "    VERDICT: unknown_family"
    echo "    THE FETCH IS READING PAGE C BUT NO PREDICTED ADDRESS APPEARED."
    echo "    per-probe: $(printf '%s ' $PROBE_OUT | sed 's/PROBE //g')"
    echo "    observed : $(printf '0x%s ' $RAW)"
    echo "    -> Decode the padding dword by hand before the next change:"
    echo "       value = 0xff810000 | (offset >> 2), so offset = (value &"
    echo "       0xffff) << 2. offset / (probe's texel y) gives the stride the"
    echo "       TP actually used. If a dword carries 0x80 in byte 2 instead,"
    echo "       the stride is right and the COORDINATE arithmetic is not:"
    echo "       x = byte0, y = byte1."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b633 DESCRIPTOR page C\|b633 BAND \|b590 row \|control into the driver\|control: fences 3/4, want\|NO SURFACE VERDICT' "$L" \
    | tail -10 | cut -c1-260
