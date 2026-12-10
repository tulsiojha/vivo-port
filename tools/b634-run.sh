#!/bin/bash
#
# b634 -- M6.2c: IS THE CLIENT'S OWN FRAME THE BAND'S TEXTURE SUBJECT?
#
# WHY THIS BOOT
#
#   b633 closed the descriptor: page C, 64x4 RGBA8 at pitch 5120, the TP used
#   PITCH (56/56 rows attributed to their own probe, zero padding dwords read).
#   The descriptor is understood. What has never happened is pointing it at a
#   surface this driver does not own.
#
#   The band has always sampled PAGE C -- a 64x4 page we fill ourselves, whose
#   texel (x,y) is the encoding 0xff80yyxx. That was the right instrument for
#   decoding a descriptor and it is the wrong subject for anything else: a
#   colour from it says what the DESCRIPTOR does, not what the CLIENT's frame
#   holds. The compositor copies surface 2 (1242x2208 at bpr 5120) over the FB
#   on every present, and this driver has never read one pixel of it back
#   through the GPU.
#
# THE CHANGE
#
#   The band's texture subject becomes the surface it is drawing into: mb[0]
#   points at that surface's physical address, WIDTH/HEIGHT/PITCH come from the
#   surface's own geometry, and the UV comes from c0.xy as before.
#
# THE PREDICTION IS A CPU READ, AND THAT IS THE WHOLE INSTRUMENT
#
#   The client's frame is not ours, so its content cannot be predicted from an
#   encoding. What CAN be predicted is the dword at the address the TP must
#   compute, and the CPU can read exactly that address. So the driver reads the
#   three probe pixels before the draw and prints them; the test is equality
#   between what the CPU found and what the band painted. The round trip is
#   exact regardless of channel order (b621: byte0 -> byte0), so this does not
#   depend on BGRA vs RGBA at all.
#
#   THE BAND COVERS ROWS 0..511 OF THE SURFACE IT SAMPLES. That is a
#   self-reference, and it cost a design pass: the band's rectangle is filled
#   with the 0xa5a5a5a5 sentinel BEFORE the draw, so a probe at row 331 would
#   have read OUR OWN FILL and the GPU's fetch would have raced the draw that
#   overwrites the rows it samples. The surface therefore has its own probes
#   (kOp2TexUVSurf): u 0.40 / 0.62 / 0.85 -> rows 883 / 1368 / 1876, all below
#   512, all non-integer products so NEAREST cannot land on a boundary.
#
# WHAT THIS BOOT DOES *NOT* ASK
#
#   It does not re-ask the stride question. PITCH vs 4 x WIDTH was closed by
#   b633 and this surface cannot re-open it: page C's padding named its own
#   byte offset, so a wrong stride reported itself; the client's frame has no
#   such padding, and a wrong stride would read some other dword of the same
#   frame. What b634 asks is ADDRESSING -- physical base, offset, geometry and
#   table slot -- not stride.
#
# THE CRITERION, AND THE ONE THING IT CANNOT DO
#
#   Attribution, not a set match (docs/11 7.177): every row line is compared
#   against the prediction printed by ITS OWN band draw, and the pairing is
#   geometric -- layer A draws 1242x512, layer B 1242x256 second and covers the
#   top rows, so row r < 256 carries layer B's probe and r >= 256 layer A's.
#
#   The weakness is that a CPU read of an arbitrary frame is only a test if the
#   frame DIFFERS where the probes land. If all three predictions are the same
#   dword, a wrong address returns that dword too and the boot cannot tell the
#   two apart. So the runner requires at least two distinct predictions and
#   otherwise refuses with `degenerate_subject` -- it does not pass. That is the
#   b633 confound one level up: a value that equals another hypothesis's value
#   has not measured anything.
#
#   Cross-rep consistency is deliberately NOT required. The client redraws its
#   frame between reps, so the same probe may legitimately read a different
#   dword next rep. b633 could demand consistency because page C was written
#   once at init; demanding it here would report a fault on a correct boot.
#
TAG="${1:-b634}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/vivo-xnu-b2.img"
MARK="b634 M6.2c SURFSUBJ"

# The client's declared geometry (its create line: 1242x2208 bpe 4 bpr 5120)
# and the rows of the surface the band itself writes. These are defined BELOW
# the "the facts" marker, not here: `verdict-exclusive.sh` re-runs that section
# alone with `set -u`, so anything the criterion needs must live inside it.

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
    local img="$1" bad=0 dump=/tmp/b634-preflight.strings
    local want_sha="4b9425fd7510f1c161ecda427912afd15874aeb92b1af0a776aa963f87883b0b"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b634)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        4ccb10a9*) echo "   that is b633 -- page C at pitch 5120. Refusing." ;;
        50818427*) echo "   that is b632 -- 64x64 at pitch 256. Refusing." ;;
        esac
        return 1
    fi

    strings -a "$img" > "$dump" 2>/dev/null
    [[ -s "$dump" ]] || { echo "!! could not read $img"; return 1; }

    # THE CMDLINE IS LOAD-BEARING AND mkimages.sh's DEFAULT IS WRONG FOR THIS.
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
        echo "!! no b634 init marker -- this is not b634."; bad=1; fi
    if ! grep -qF "b634 SURF id %u 0x%08x+0x%x %ux%u bpr %u seg 0x%llx kaddr 0x%llx read %u/3" "$dump"; then
        echo "!! the SURF line does not carry the geometry, the kaddr and the"
        echo "   READ COUNT -- a prediction of 0 would be ambiguous between a"
        echo "   black pixel and a skipped read."; bad=1; fi
    if ! grep -qF "one texel of %s; predict texel (%u,%u) -> 0x%08x" "$dump"; then
        echo "!! the band line does not print its own subject, texel and"
        echo "   prediction -- attribution would be impossible."; bad=1; fi
    if ! grep -qF "b634 NONBANDAFTER descriptor CONST1 0x%08x" "$dump"; then
        echo "!! no NONBANDAFTER line -- the per-arm separation would be"
        echo "   argued from code rather than witnessed after the band."; bad=1; fi
    if ! grep -qF "b634 DESCPAGEC page C 0x%08x" "$dump"; then
        echo "!! no DESCPAGEC line -- the page-C subject is unwitnessed."; bad=1; fi
    if ! grep -qF "u 0.40 -> texel" "$dump"; then
        echo "!! the surface probes are not the below-the-band set -- a probe"
        echo "   inside rows 0..511 would read our own sentinel fill."; bad=1; fi
    if ! grep -qF "prog %s op 0x%08x 0x%08x" "$dump"; then
        echo "!! the band line does not print the program's BYTES -- the"
        echo "   sampler could not be told from the varying reader."; bad=1; fi
    # --- THE FIXED b584 LINE (7 conversions, 6 arguments before b632). ---
    if ! grep -qF "byte1 predicts 0x%02x" "$dump"; then
        echo "!! the b584 line is still the broken 7-conversion form."; bad=1; fi
    # --- THE PREVIOUS BUILD'S DESCRIPTOR LINE MUST BE GONE. b634 renames
    #     b633's to DESCPAGEC, so if b633's is still here the kernel in this
    #     image is not the one that was built -- the trap mkimages paid for
    #     when it packaged a PREBUILT kernel and reproduced b630's sha256. ---
    if grep -qF "b633 DESCRIPTOR page C" "$dump"; then
        echo "!! b633's descriptor line is still in the image -- this package"
        echo "   carries a stale kernel. Refusing."; bad=1; fi
    # --- b633's and b631's markers are EXPECTED to still be here. ---
    if ! grep -qF "b633 M6.2b PITCHSEP" "$dump"; then
        echo "!! b633's marker is missing -- this tree is not b634's ancestor."; bad=1; fi
    if ! grep -qF "b631 VPC BLOCK at w=%u" "$dump"; then
        echo "!! b631's order witness is missing -- not b634's ancestor."; bad=1; fi

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b634's; SURFSUBJ + SURF(geometry/kaddr/"
    echo "               read-count) + BAND(subject/texel/prediction) +"
    echo "               NONBANDAFTER + DESCPAGEC + below-the-band probes IN;"
    echo "               b633's descriptor line GONE (no stale kernel);"
    echo "               b633/b631 ancestry present; cpus=2 metal=2"
    echo "               op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b634: is the CLIENT'S own frame the band's texture subject? ==="

L="/tmp/${TAG}-live.log"
if [[ "${PREFLIGHT_ONLY:-0}" == "1" ]]; then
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
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b634.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b634.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b634.log
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1
fi

echo
echo "=== the facts, measured from the log ==="
# The client's declared geometry (its create line: 1242x2208 bpe 4 bpr 5120),
# and OP2_FB_BAND_ROWS -- the rows of the surface the band itself writes, and
# therefore the rows a probe must avoid. Defined here so the criterion is
# self-contained: verdict-exclusive.sh re-runs this section alone under
# `set -u` and supplies only $L and $MARK.
CW=1242
CH=2208
CBPR=5120
BAND_ROWS=512
SZ=$(wc -c < "$L" 2>/dev/null || echo 0)
# --- AN EMPTY CAPTURE IS NOT A WRONG IMAGE (b633, first run). ---
CAPTURE_MIN=64
# NOT `grep -c ... || echo 0`: grep -c prints 0 AND exits 1, so the fallback
# fires on the ordinary no-panic path and P becomes "0\n0". A command
# substitution's EXIT STATUS is part of its VALUE.
P=$(grep -ac 'OP2 PANIC' "$L" 2>/dev/null); P=${P:-0}
SURFN=$(grep -ac 'b634 SURF id ' "$L" 2>/dev/null); SURFN=${SURFN:-0}
NOSURFN=$(grep -ac 'b634 NOSURF id ' "$L" 2>/dev/null); NOSURFN=${NOSURFN:-0}
BANDN=$(grep -ac 'b634 BAND ' "$L" 2>/dev/null); BANDN=${BANDN:-0}
ROWN=$(grep -ac 'b590 row ' "$L" 2>/dev/null); ROWN=${ROWN:-0}
RET=$(grep -ac 'all three tail packets returned' "$L" 2>/dev/null); RET=${RET:-0}
V1=$(grep -a 'b623 band ' "$L" 2>/dev/null | grep -ac 'var 1'); V1=${V1:-0}
# --- WHICH PROGRAM THE BAND RAN, BY ITS FIRST TWO INSTRUCTION DWORDS. ---
#   kIr3SamTex   00000000 20244004   mov r1.x, c0.x
#   kIr3FsVarCol 02c04040 c7c20000   ldlv r0.xy, l[32]
PROG=$(grep -a 'b634 BAND ' "$L" | tail -1 \
       | sed -n 's/.*op 0x\([0-9a-f]\{8\}\) 0x\([0-9a-f]\{8\}\).*/\1 \2/p')

# --- THE SURF LINE: geometry, the read count, and the three predictions. ---
SURFLINE=$(grep -a 'b634 SURF id ' "$L" | tail -1)
SID=$(printf '%s' "$SURFLINE" | sed -n 's/.*SURF id \([0-9]\{1,\}\) .*/\1/p')
SGEO=$(printf '%s' "$SURFLINE" \
       | sed -n 's/.*+0x[0-9a-f]\{1,\} \([0-9]\{1,\}\)x\([0-9]\{1,\}\) bpr \([0-9]\{1,\}\) .*/\1 \2 \3/p')
SW=$(printf '%s' "$SGEO" | cut -d' ' -f1)
SH=$(printf '%s' "$SGEO" | cut -d' ' -f2)
SBPR=$(printf '%s' "$SGEO" | cut -d' ' -f3)
NREAD=$(printf '%s' "$SURFLINE" | sed -n 's/.*read \([0-9]\{1,\}\)\/3 .*/\1/p')
# --- THE THREE PREDICTIONS. The driver prints the word "texel" ONCE, before
#     the first, and then bare "tx,ty) 0xdword" for the other two:
#
#       (u 0.40 -> texel 496,883) 0xff203040, (0.62 -> 770,1368) 0xff405060,
#       (0.85 -> 1055,1876) 0xff607080
#
#     A first version of this parse anchored on "texel" and therefore found
#     exactly ONE prediction, so every fixture fell through to
#     `degenerate_subject`. The fixtures caught it; anchoring on the SHAPE
#     rather than on a word is the fix.
SP=$(printf '%s' "$SURFLINE" | grep -o '[0-9]\{1,\},[0-9]\{1,\}) 0x[0-9a-f]\{8\}')
SP1=$(printf '%s\n' "$SP" | sed -n '1s/.*0x\([0-9a-f]\{8\}\)$/\1/p')
SP2=$(printf '%s\n' "$SP" | sed -n '2s/.*0x\([0-9a-f]\{8\}\)$/\1/p')
SP3=$(printf '%s\n' "$SP" | sed -n '3s/.*0x\([0-9a-f]\{8\}\)$/\1/p')
STY1=$(printf '%s\n' "$SP" | sed -n '1s/^[0-9]\{1,\},\([0-9]\{1,\}\)).*/\1/p')
STY2=$(printf '%s\n' "$SP" | sed -n '2s/^[0-9]\{1,\},\([0-9]\{1,\}\)).*/\1/p')
STY3=$(printf '%s\n' "$SP" | sed -n '3s/^[0-9]\{1,\},\([0-9]\{1,\}\)).*/\1/p')
STX1=$(printf '%s\n' "$SP" | sed -n '1s/^\([0-9]\{1,\}\),.*/\1/p')
STX2=$(printf '%s\n' "$SP" | sed -n '2s/^\([0-9]\{1,\}\),.*/\1/p')
STX3=$(printf '%s\n' "$SP" | sed -n '3s/^\([0-9]\{1,\}\),.*/\1/p')

# --- b590's OWN before line: an independent statement of the same geometry,
#     written by code this boot did not touch. Two writers that must agree. ---
BEFLINE=$(grep -a 'b590 before: surface ' "$L" | tail -1)
BGEO=$(printf '%s' "$BEFLINE" \
       | sed -n 's/.*surface [0-9]\{1,\} \([0-9]\{1,\}\)x\([0-9]\{1,\}\) bpr \([0-9]\{1,\}\).*/\1 \2 \3/p')
BW=$(printf '%s' "$BGEO" | cut -d' ' -f1)
BH=$(printf '%s' "$BGEO" | cut -d' ' -f2)
BBPR=$(printf '%s' "$BGEO" | cut -d' ' -f3)

# --- THE SEPARATION WITNESS, ON THE FAR SIDE OF THE BAND. ---
AFTERLINE=$(grep -a 'b634 NONBANDAFTER descriptor' "$L" | tail -1)
# The ACTUAL is the CONST1 followed by "mip"; the EXPECTED appears later in
# parentheses. Anchoring on "mip" makes the two unambiguous.
AC1=$(printf '%s' "$AFTERLINE" \
      | sed -n 's/.*CONST1 0x\([0-9a-f]\{8\}\) CONST2 0x[0-9a-f]\{8\} mip\[0\].*/\1/p')
# What page C's descriptor is, and what the client's surface would be.
PAGEC_C1=$(printf '0x%08x' $(( (64 << 14) | 4 )))
SURF_C1=$(printf '0x%08x' $(( (${SW:-0} << 14) | ${SH:-0} )))
SURF_C2=$(printf '0x%08x' $(( (${SBPR:-0} & 0x3ffff) << 12 )))

# --- A band line whose subject is neither of this build's two subjects. ---
SUBJUNK=$(grep -a 'b634 BAND ' "$L" 2>/dev/null \
          | grep -vc "one texel of \(page C\|the CLIENT'S surface (CPU read)\);")
SUBJUNK=${SUBJUNK:-0}

# =====================================================================
# THE ATTRIBUTION -- THE CRITERION, NOT A SUMMARY OF IT.
#
# Every row line is compared against the prediction printed by ITS OWN band
# draw. The pairing is geometric: the two band draws of a rep differ in height
# (512 and 256), the shorter one is issued second and covers the top rows, so
# row r < min(h) belongs to the shorter draw and r >= min(h) to the taller.
#
# Output:
#   ATTR total=<n> ok=<n> bad=<n> thr=<h>
#   OBS  <probe> <dword>        one per correct row, keyed by ITS OWN probe
#   BAD  probe=<p> want=<d> got=<l>/<m>/<r> row=<r>
# =====================================================================
ATTR_OUT=$(awk '
/ b634 BAND / {
    if (match($0, /b634 BAND [0-9]+x[0-9]+/)) {
        seg = substr($0, RSTART, RLENGTH); n = split(seg, a, "x"); h = a[n] + 0
    } else h = -1
    p = -1
    if (match($0, /probe [0-9]+/)) p = substr($0, RSTART + 6, RLENGTH - 6) + 0
    d = ""
    if (match($0, /-> 0x[0-9a-f]+/)) d = substr($0, RSTART + 3, RLENGTH - 3)
    if (nh == 0) { h1 = h; p1 = p; d1 = d; nh = 1 }
    else if (nh == 1 && h != h1) { h2 = h; p2 = p; d2 = d; nh = 2 }
    else if (nh == 2) {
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
    # NOTE: no apostrophes in these comments. The awk program is a single
    # quoted shell string, so one apostrophe ends it mid-program and awk then
    # sees a truncated script -- which fails as an EMPTY RESULT, not an error
    # in the log. It cost one debugging round in b633; not worth a second.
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

# The observed dword per probe, for DISPLAY only. b633 could require a probe to
# read the same dword every rep; b634 cannot -- the client redraws its frame
# between reps, so a differing dword is legitimate and is not a latch. What
# detects a latch here is A_BAD: a row carrying ANOTHER draw's prediction.
PROBE_OUT=$(printf '%s\n' "$ATTR_OUT" | awk '
/^OBS / { n[$2]++; d[$2, n[$2]] = $3; next }
END {
    for (p = 1; p <= 99; p++) {
        if (!n[p]) continue
        same = 1
        for (i = 2; i <= n[p]; i++) if (d[p, i] != d[p, 1]) same = 0
        if (same) printf "PROBE %d %s n=%d\n", p, d[p, 1], n[p]
        else      printf "PROBE %d VARIES n=%d\n", p, n[p]
    }
}')

# How many DISTINCT predictions the CPU produced. One means the frame is flat
# where the probes land and no address can be distinguished from any other.
DISTINCT=$(printf '%s\n' "$SP1" "$SP2" "$SP3" | sort -u | grep -c '[0-9a-f]')

# Any probe inside the rows the band itself writes.
INBAND=0
for y in "$STY1" "$STY2" "$STY3"; do
    if [[ -n "$y" ]] && (( y < BAND_ROWS )); then INBAND=1; fi
done

# Geometry: the client's declared frame, not merely some surface.
GEO_OK=0
if [[ "$SW" == "$CW" && "$SH" == "$CH" && "$SBPR" == "$CBPR" ]]; then
    GEO_OK=1
fi
# Corroboration by b590's own before line, when it is present.
CORR_OK=1
if [[ -n "$BW" ]]; then
    if [[ "$BW" != "$SW" || "$BH" != "$SH" || "$BBPR" != "$SBPR" ]]; then
        CORR_OK=0
    fi
fi
# The separation, witnessed after the band.
SEP_OK=0
if [[ -n "$AC1" && "$AC1" == "${PAGEC_C1#0x}" && "$AC1" != "${SURF_C1#0x}" ]]; then
    SEP_OK=1
fi

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    b634 SURF lines      : $SURFN   (NOSURF: $NOSURFN)"
echo "    subject              : id ${SID:-?} ${SW:-?}x${SH:-?} bpr ${SBPR:-?}  (client declares ${CW}x${CH} bpr ${CBPR})"
echo "    b590 before says     : ${BW:-<absent>}x${BH:-?} bpr ${BBPR:-?}"
echo "    CPU reads executed   : ${NREAD:-?}/3"
echo "    predictions          : ${SP1:-?} ${SP2:-?} ${SP3:-?}   (distinct: $DISTINCT)"
echo "    probe rows           : ${STY1:-?} ${STY2:-?} ${STY3:-?}   (band writes rows 0..$((BAND_ROWS-1)))"
echo "    band program (bytes) : ${PROG:-<absent>}  (sampler is 00000000 20244004)"
echo "    b634 BAND lines      : $BANDN   (unrecognised subject: $SUBJUNK)"
echo "    rows                 : $ROWN"
echo "    ATTRIBUTION          : $A_OK of $A_TOT rows matched their OWN draw"
echo "                           ($A_BAD wrong)"
echo "    per-probe observed   : $(printf '%s ' $PROBE_OUT | sed 's/PROBE //g')"
echo "    separation (after)   : ${AC1:-<absent>}  (page C is ${PAGEC_C1#0x}, the surface would be ${SURF_C1#0x})"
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
    echo "    the image. This is NOT 'wrong_image': the marker is absent because"
    echo "    NOTHING was read, not because the build is wrong."
    echo "    -> Check, in order: is the phone powered and does it appear in"
    echo "       \`fastboot devices\` or as /dev/cu.usbmodem*; is the cable"
    echo "       seated; did it hard-reset. The flash itself succeeded, so this"
    echo "       is a capture-path failure, not a write one."
elif ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b634. The init marker is absent and it prints"
    echo "    unconditionally, so this is not a dead boot's silence."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. This build adds no call and removes none -- it points"
    echo "    mb[0] at another surface, reads three pixels and prints -- so a"
    echo "    panic here names the surface lookup or the CPU read of its"
    echo "    memory, and the log's last line is the only evidence."
elif (( V1 > 0 )); then
    echo "    VERDICT: still_declaring"
    echo "    THE PRECONDITION FAILED: $V1 band line(s) print var 1, so the"
    echo "    varying is still declared and the pipe is wedged. Any colour read"
    echo "    is layer A's alone. Refusing to read the surface through it."
elif [[ -n "$PROG" && "$PROG" != "00000000 20244004" ]]; then
    echo "    VERDICT: wrong_program"
    echo "    THE BAND DID NOT RUN THE SAMPLER: its first two instruction dwords"
    echo "    are ${PROG}, and kIr3SamTex's are 00000000 20244004. A colour"
    echo "    from another program is not a reading of the client's frame."
elif (( SURFN == 0 )); then
    echo "    VERDICT: nosurf"
    echo "    THE SUBJECT WAS NEVER THE CLIENT'S SURFACE. No 'b634 SURF' line,"
    echo "    and $NOSURFN NOSURF line(s) say why: the surface was absent, had"
    echo "    no memory descriptor, was not one run below 4 GB, or did not fit"
    echo "    the descriptor's fields."
    echo "    -> This is a REFUSAL, not a null: the band measured page C, so"
    echo "       nothing here is a statement about the client's frame. Read the"
    echo "       NOSURF line's reason and fix the precondition."
elif [[ "$NREAD" != "3" ]]; then
    echo "    VERDICT: no_prediction"
    echo "    ONLY ${NREAD:-0} OF 3 CPU READS EXECUTED, so a prediction of"
    echo "    0x00000000 for the others would be ambiguous between a black pixel"
    echo "    and a read that never happened. The comparison has no meaning for"
    echo "    those probes and the boot is not a measurement of them."
    echo "    -> kaddr is printed on the SURF line: 0 means kernelAddress() gave"
    echo "       nothing, so the surface is not mapped where the CPU can read it."
elif (( GEO_OK == 0 )); then
    echo "    VERDICT: wrong_geometry"
    echo "    THE SUBJECT IS SOME OTHER SURFACE: ${SW:-?}x${SH:-?} bpr ${SBPR:-?},"
    echo "    and the client declares ${CW}x${CH} bpr ${CBPR}. This boot's"
    echo "    question is about the CLIENT'S frame, so a different surface is a"
    echo "    different question -- not a null about this one."
    echo "    -> The band targets op2_fb_last_shown_id, the surface the"
    echo "       compositor actually copies; if that is not the client's, the"
    echo "       compositor is copying something else and that is the finding."
elif (( INBAND )); then
    echo "    VERDICT: probe_in_band"
    echo "    A PROBE LANDED IN THE ROWS THE BAND ITSELF WRITES (rows"
    echo "    ${STY1:-?}/${STY2:-?}/${STY3:-?} against 0..$((BAND_ROWS-1)))."
    echo "    Those rows are filled with the 0xa5a5a5a5 sentinel BEFORE the"
    echo "    draw, so the CPU read would return OUR OWN FILL and the GPU's"
    echo "    fetch would race the draw overwriting the rows it samples."
    echo "    -> That is a prediction of the instrument, not of the client's"
    echo "       frame. The surface probes must all sit below row $BAND_ROWS."
elif (( CORR_OK == 0 )); then
    echo "    VERDICT: subject_mismatch"
    echo "    TWO WRITERS DISAGREE ABOUT THE SAME SURFACE. The b634 SURF line"
    echo "    says ${SW:-?}x${SH:-?} bpr ${SBPR:-?}; b590's own before line says"
    echo "    ${BW:-?}x${BH:-?} bpr ${BBPR:-?}. Both read the same fields of the"
    echo "    same OP2Surface, so one of them is reporting a surface that is not"
    echo "    the one being drawn into."
    echo "    -> Do not pick one. Find which lookup is stale before reading any"
    echo "       colour: a descriptor built from the wrong geometry addresses"
    echo "       the right buffer wrongly, which looks exactly like a bad fetch."
elif (( BANDN == 0 )); then
    echo "    VERDICT: no_band"
    echo "    THE BAND NEVER RAN. The SURF line printed, so the subject was"
    echo "    found, but no draw followed. Check the sentinel fill and the"
    echo "    surface id before the sampler."
elif (( ROWN == 0 )); then
    echo "    VERDICT: no_row"
    echo "    THE BAND RAN BUT NO ROW LINE EXISTS, so nothing was read back and"
    echo "    no colour can be compared with any prediction."
elif (( SUBJUNK > 0 )); then
    echo "    VERDICT: unknown_subject"
    echo "    A BAND LINE NAMES A SUBJECT THIS BUILD DOES NOT HAVE ($SUBJUNK"
    echo "    line(s)). The two subjects are 'page C' and 'the CLIENT'S surface"
    echo "    (CPU read)'; anything else means the selection changed and the"
    echo "    predictions beside it may describe a different texture than the"
    echo "    descriptor named."
elif (( A_TOT == 0 )); then
    echo "    VERDICT: unattributable"
    echo "    THE ROWS COULD NOT BE PAIRED WITH THEIR OWN BAND DRAW, so the"
    echo "    criterion this runner exists for cannot be evaluated. $BANDN band"
    echo "    line(s), $ROWN row line(s), and no usable height split."
    echo "    -> This is a REFUSAL, not a null. The pairing assumes the two"
    echo "       submissions differ in height and the shorter covers the top"
    echo "       rows; if that stopped being true the attribution must be"
    echo "       rebuilt before any colour is read."
elif (( DISTINCT < 2 )); then
    echo "    VERDICT: degenerate_subject"
    echo "    THE FRAME IS FLAT WHERE THE PROBES LAND: all three CPU reads gave"
    echo "    ${SP1:-?}, so a WRONG address would have returned that dword too."
    echo "    The boot cannot distinguish a correct fetch from an incorrect one,"
    echo "    which makes a pass here meaningless -- so it refuses."
    echo "    -> This is the b633 confound one level up: a value that equals"
    echo "       another hypothesis's value has not measured anything. Make the"
    echo "       frame differ at the three probe texels (a coloured client, or"
    echo "       probes chosen over a boundary) and re-run."
elif (( SEP_OK == 0 )); then
    echo "    VERDICT: separation_failed"
    echo "    THE PER-ARM SEPARATION WAS NOT WITNESSED AS HOLDING. The first"
    echo "    non-band draw AFTER the band's own reported CONST1"
    echo "    ${AC1:-<absent>}; page C is ${PAGEC_C1#0x} and the client's"
    echo "    surface would be ${SURF_C1#0x}."
    if [[ -z "$AC1" ]]; then
        echo "    -> The line is ABSENT, so no non-band draw happened after the"
        echo "       band and the claim was never tested. That is 'never got"
        echo "       there', not 'it held'."
    else
        echo "    -> It carries the SURFACE's descriptor, so the band's texture"
        echo "       state reached the client's draws: no band colour is then a"
        echo "       reading of the surface alone."
    fi
elif (( A_BAD > 0 )); then
    echo "    VERDICT: mixed"
    echo "    THE MAPPING IS NOT THE IDENTITY: $A_BAD of $A_TOT rows carry a"
    echo "    dword other than their own draw's CPU-read prediction."
    echo "    per-probe observed: $(printf '%s ' $PROBE_OUT | sed 's/PROBE //g')"
    echo "    -> Two causes, and the rows above tell them apart. If a bad row"
    echo "       carries ANOTHER probe's prediction, that is the per-arm latch"
    echo "       (docs/11 7.106): the fetch used a different draw's descriptor."
    echo "       If it carries a dword no probe predicted, suspect the LIVE"
    echo "       FRAME: the client redraws between the CPU read and the row"
    echo "       readback, so a mismatch of a few rows is a race, not a fault."
else
    echo "    VERDICT: surf_sampled"
    echo "    THE BAND PAINTED WHAT THE CPU FOUND IN THE CLIENT'S OWN FRAME."
    echo "    subject   : surface ${SID} at ${SW}x${SH} bpr ${SBPR} -- the"
    echo "                client's declared frame, corroborated by b590's own"
    echo "                before line (${BW}x${BH} bpr ${BBPR})"
    echo "    descriptor: CONST1 ${SURF_C1#0x} (WIDTH ${SW}, HEIGHT ${SH}),"
    echo "                CONST2 ${SURF_C2#0x} (PITCH ${SBPR})"
    echo "    probes    : (${STX1:-?},${STY1:-?})/(${STX2:-?},${STY2:-?})/(${STX3:-?},${STY3:-?})"
    echo "                offsets $(( ${STY1:-0} * ${SBPR:-0} + ${STX1:-0} * 4 ))/"
    echo "                        $(( ${STY2:-0} * ${SBPR:-0} + ${STX2:-0} * 4 ))/"
    echo "                        $(( ${STY3:-0} * ${SBPR:-0} + ${STX3:-0} * 4 ))"
    echo "                = y*${SBPR} + x*4, all rows below $BAND_ROWS"
    echo "    reads     : ${NREAD}/3 executed, $DISTINCT distinct predictions"
    echo "    rows      : $A_OK of $A_TOT matched their own draw; separation"
    echo "                witnessed after the band (CONST1 ${AC1})"
    echo "    -> The descriptor addresses a surface this driver does not own, at"
    echo "       a stride it does not control, and the GPU returned the dword"
    echo "       that lives there. The sampler is now a read primitive for the"
    echo "       client's frame -- ONE TEXEL PER DRAW, because the UV is a"
    echo "       constant in c0.xy and the sweep is across draws."
    echo "    -> NOT yet: compositing the frame. That needs a per-fragment UV,"
    echo "       which is the varying (M6.1) and is parked (docs/11 7.175)."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b634 SURF id \|b634 BAND \|b634 NONBAND\|b634 NOSURF\|b590 before: surface \|b590 row \|b634 DESCPAGEC' "$L" \
    | tail -12 | cut -c1-260
