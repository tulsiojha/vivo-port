#!/bin/bash
#
# b603 -- THE VARYING. M6.1, and the first boot in this port whose fragment
# stage reads a value that differs from fragment to fragment.
#
# WHERE b602 LEFT IT (docs/11 §7.136-141)
#
#   M4 is closed 4/4: extent, layers, alpha, clip, each one boot, each one a
#   number that partitions the extent b596 measured. And M3/M4 built a
#   COMPOSITOR THAT NOTHING CALLS -- b602's own capture shows CoreAnimation
#   asking for a two-layer 1242x2208 frame while `commit` answers with a canned
#   fill (§7.137).
#
#   §7.138 then inverted the plan. The gap was not the texture descriptor.
#   `kIr3SamTex` takes its UV from `c0.x`/`c0.y`, which are CONSTANTS, so every
#   fragment in the draw sampled the SAME texel; `kIr3FetchVertex` emits no
#   varying; `PC_PRIM_VTX_CNTL` is 0x240, i.e. STRIDE_IN_VPC 0. THIS DRIVER HAD
#   NO INTERPOLATED VALUE ANYWHERE, and that -- not the address -- is what stood
#   between M4 and a composited image.
#
# WHAT THIS BOOT CHANGES -- ONE PROGRAM AND ONE DECLARATION
#
#   A new fragment program, `kIr3FsVarTex`, FIVE instructions -- the same length
#   as every program in this file:
#
#     ldlv.f32 r1.xy, l[8], 2         read the varying from local storage
#     mul.f32  r1.x, r1.x, c0.x       scale by 1/w
#     mul.f32  r1.y, r1.y, c0.y       scale by 1/h
#     sam.f32  r0.xyzw, r1.xy, s#0, t#0   (kIr3SamTex's own dword pair)
#     end                             (kIr3SamTex's own dword pair)
#
#   AND NO VERTEX PROGRAM CHANGE AT ALL, which is the whole point of §7.141.
#   `kIr3FetchVertex` already loads the position into r1 and never writes it
#   again, so declaring `SP_VS_OUT[0].A_REGID = regid(1,0) = 4` EXPORTS a
#   register that is already correct. TOTAL_IN stays 2, no second attribute is
#   added, and the 5-instruction invariant that has made every program swap
#   attributable since b514 is preserved.
#
#   §7.140's design would have worked and would have cost that invariant: a
#   7-instruction vertex program, a second attribute, and `VFD_DECODE[1]`. It
#   is not written. The cheaper design is not a shortcut; it is the one that
#   keeps the instrument clean.
#
#   Four state registers, all emitted only for this one draw:
#
#     SP_VS_OUT[0]      0x608        A_COMPMASK 0x6 | A_REGID 4 << 8
#     SP_VS_PARAM_REG   0x00100000   TOTALVSOUTVAR 1 at 20:24
#     SP_VS_VPC_DST[0]  8            after r0 (0..3) and the clip (4..7)
#     FLAT_SHAD_MODE_0  0            smooth, per varying
#
#   and `PC_PRIM_VTX_CNTL` moves 0x240 -> 0x241, STRIDE_IN_VPC 0 -> 1: "this
#   vertex shader hands the VPC one vec4 of varying".
#
#   THE SCALE IS `c0.x = 1/w, c0.y = 1/h`, written in drawPrepare()'s constant
#   block -- not poked from outside, because that block re-copies kFsConst on
#   every call and a value written outside it never survives.
#
# THE INSTRUMENT: A SPATIAL SPLIT, NOT A COLOUR
#
#   Every previous round measured a COLOUR, which could always be produced by a
#   constant. This one measures a SHAPE. The texture page is b561's 16x16, white
#   for texel x < 8 and black above, and the sampler is NEAREST on both filters
#   (A306_TEXSAMP0 -- no bilinear blend to soften the edge). So:
#
#     u runs 0..1 across the 1242 columns; texel 8 begins at ceil(1242*8/16)=621
#     layer B is the top 256 rows
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   every rep (8 of them):
#
#     b603 VAR 1242x256 -- ... the page is white left of 621 and black right
#     b603 LINK VS_OUT0 0x00000608 PARAM 0x00100000 VPC_DST0 8 FLAT 0 PRIMVTX 0x241
#     b603 SCALE c0x 0x3a5310e7 c0y 0x3b800000 -- 1/1242 and 1/256
#
#     ours        layer A, rows 256..511   1242 x 256       = 317952
#     other       white, columns 0..620     621 x 256       = 158976
#     zero        black, columns 621..1241  621 x 256       = 158976
#     untouched                                               =      0
#                                                   total   = 635904 = b596
#
#     other first  ffffffff/158976
#     map r0..r3   24 cells of X, then 24 of 0
#     map r4..r7   48 cells of #
#     panel        the top band is WHITE on the left half and BLACK on the
#                  right half, cyan below -- a full-width split, not a clip
#
#   The two float words are COMPUTED, not typed: 1/1242 and 1/256 are what the
#   kernel writes from the geometry it was given, and the verdict recomputes
#   both from the numbers the capture prints (b566's rule).
#
# THE FALSIFIERS, ALSO WRITTEN IN ADVANCE
#
#   other 317952, zero 0    -> ONE COLOUR across the whole width. A correct
#                              varying cannot produce one colour, so the varying
#                              was FLAT: every fragment read the same value.
#                              That is §7.138's symptom through a different
#                              program, and it points at VPC_DST/ldlv reading
#                              the wrong slot, not at the sampler.
#   split near 1/16 width   -> the UV is UNSCALED: the mul.f did not happen or
#                              c0.x is not 1/w, so the varying is in pixels.
#   untouched 317952        -> layer B drew nothing; read its b587 line.
#   ours != 317952          -> layer A moved, and layer A passes no varying, so
#                              the b603 state is leaking past its draw.
#   LINK missing            -> REFUSED. The counts would describe a draw whose
#                              fragment stage had nothing to interpolate, and
#                              "the varying did not arrive" would be the wrong
#                              conclusion from the right observation.
#
# WHY THE THREE M4 LEVERS ARE AT ZERO, AND WHY THAT IS NOT THREE VARIABLES
#
#   None is under test and each would confound:
#
#   clip 0    b602 clipped layer B at 621 of 1242 columns -- THE SAME COLUMN
#             this boot predicts the split at. A scissor there produces the
#             identical `other 158976 / zero 158976`, and `untouched` would then
#             be reading the scissor rather than the varying. This is the one
#             trap in the round, and it is why the clip is removed rather than
#             left alone.
#   alpha 0   a blend would turn a two-valued test into a continuum.
#   tag 0     kIr3FsVarTex never reads c0.z, so a tag would be a lever
#             connected to nothing while its line claimed to move the colour.
#
#   Layer A keeps b602's byte stream exactly and is the control in the same
#   boot. The one thing that differs between the layers is `var`.
#
# THE OTHER THING THIS BOOT HAD TO FIX, AND IT IS NOT THE VARIABLE
#
#   `op2_c3_tex_state()` was gated on `gOP2FsTex`, which is the SWEEP's flag and
#   false for the band. Without a second term the band would execute `sam` with
#   no sampler, descriptor or mip table bound -- a fault or a garbage texel, and
#   either would look like "the varying did not arrive". The gate now reads
#   `gOP2FsTex || gOP2BandVar != 0`. This is a precondition, not a lever: with
#   it absent the round measures nothing.
#
TAG="${1:-b603}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b603-b1.img"

FB="./tools/platform-tools/fastboot"
[[ -x "$FB" ]] || FB="/opt/homebrew/bin/fastboot"
[[ -x "$FB" ]] || FB="fastboot"

fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

# b543: `[ -n "$out" ]` called host noise a device. Require the mode word the
# format actually carries, and print what was rejected.
wait_fastboot() {
    local i out lastnoise=""
    for i in $(seq 1 "${1:-400}"); do
        if out=$(fb "$FB" devices 2>/dev/null); then
            case "$out" in
            *fastboot*) return 0 ;;
            esac
            [ -n "$out" ] && lastnoise="$out"
        fi
        sleep 1
    done
    if [ -n "$lastnoise" ]; then
        echo "    (no device; last non-device output was: $(printf '%s' "$lastnoise" | head -1))" >&2
    fi
    return 1
}

recover() {
    local attempt
    if [[ "${FLASHED:-0}" != "1" || "${GOTLOG:-0}" == "1" ]]; then
        echo "    (run reached its capture; leaving the phone as it is)"
        return 0
    fi
    echo "=== recovery: flashed but captured nothing -- flashing the safe image ==="
    for attempt in 1 2 3; do
        if wait_fastboot 40; then
            if fb "$FB" flash boot "$RECOVERY" >/tmp/flash-rec.log 2>&1; then
                fb "$FB" reboot >/dev/null 2>&1
                echo "    RECOVERED - safe image (op2_gpu=0) flashed and booted"
                return 0
            fi
        fi
        echo "    recovery attempt ${attempt}: no fastboot"
        sleep 3
    done
    echo "    (device left as-is)"
    return 0
}
trap 'rc=$?; recover; exit $rc' EXIT

flash_boot() {
    local img="$1" attempt
    for attempt in 1 2 3; do
        if fb "$FB" flash boot "$img" > /tmp/flash.log 2>&1; then
            tail -2 /tmp/flash.log
            return 0
        fi
        echo "    flash attempt ${attempt} FAILED:"
        grep -a "FAILED\|error" /tmp/flash.log | sed 's/^/      /'
        # b599 -- e000404f is a USB WRITE failure, and the three attempts below
        # are not three independent tries: if the first send is cut (a killed
        # host process, a suspended laptop), the endpoint stays wedged and every
        # later attempt fails at the same byte. The remedy is a POWER CYCLE back
        # into fastboot, not a fourth attempt -- so the message says so rather
        # than looping into the same wall.
        if grep -qa "e000404f" /tmp/flash.log; then
            echo "    (e000404f: the USB endpoint is wedged. The boot partition"
            echo "     still holds the PREVIOUS image -- nothing was written --"
            echo "     but the next flash needs a power cycle into fastboot.)"
        fi
        fb "$FB" reboot-bootloader >/dev/null 2>&1
        sleep 14
        wait_fastboot 90 || return 1
        sleep 2
    done
    return 1
}

preflight() {
    local img="$1" bad=0 dump=/tmp/b603-preflight.strings
    # b596 -- IDENTITY IS THE HASH. This round's change is a program and four
    # register words, all computed at run time, so no string marker can tell
    # b603 from b602 by itself: the b603 lines are new, but the numbers they
    # print do not appear in the image. The hash is the only check that says
    # "this is the image I built".
    local want_sha="3d916b6fdc13a9aa8c1c1d8ba3360780e7148d82375e1911cffdb737765bbc1c"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha"
        echo "   got  ${got_sha:-<unreadable>}"
        return 1
    fi

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- our bundle would never be loaded"
        bad=1
    fi
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! $img carries op2fb_bands=1 -- the test bands would paint over"
        bad=1
    fi
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! $img does NOT carry cpus=2 -- the phone will boot-loop at ~6 s"
        bad=1
    fi

    local want=$(( (1<<0) | (1<<1) | (1<<2) | (1<<3) | (1<<4) | (1<<5) | \
                  (1<<6) | (1<<7) | (1<<8) | (1<<9) | (1<<10) ))
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ -z "$gpuarg" ]]; then
        echo "!! $img carries no op2_gpu= at all."; bad=1
    else
        if (( gpuarg != want )); then
            echo "!! op2_gpu=$gpuarg but b513 ran $want"; bad=1
        fi
        if (( gpuarg & (1<<12) )); then
            echo "!! op2_gpu=$gpuarg sets SYSMEM -- that kills the boot at ~4.5 s"
            bad=1
        fi
    fi

    # REQUIRED -- every string below is one THIS build prints, checked against
    # `strings -a out/b603-b1.img` before this runner was written. The three
    # b603 lines are the instrument; the rest are inherited and must still be
    # there, or the image is not the one just built.
    local t
    for t in "b603 VAR %ux%u -- the FS reads the varying (ldlv l[8])" \
             "b603 LINK VS_OUT0 0x%08x PARAM 0x%08x VPC_DST0 %u FLAT %u" \
             "b603 SCALE c0x 0x%08x c0y 0x%08x" \
             "b602 CLIP %ux%u scissor %u tl 0x%08x br 0x%08x" \
             "b601 DRAW %ux%u tag %u alpha 0x%08x blend %u" \
             "b601 ALPHA c1x 0x%08x -> r0.w -> A, blend %u" \
             "b600 map legend . sentinel # ours X other 0 zero" \
             "b599 TAG %ux%u tag %u -> c0z 0x%08x" \
             "b599 TAG %ux%u tag 0 -> no override" \
             "the RED byte is the arm (tag %u from %s)" \
             "b592 rep %u of %u at vsync %u tick %llu" \
             "b594 BAND PLAIN geom %ux%u pitch %u" \
             "b592 M3 armed: %u GPU draws" \
             "b590 sentinel 0x%08x into rows 0..%u of %u columns" \
             "b590 written x %u..%u y %u..%u" \
             "b590 written NOTHING in %ux%u" \
             "b590 other first %08x/%u" \
             "b590 row %u all sentinel" \
             "b590 row %u x %u..%u ours %u zero %u other %u sent %u" \
             "b590 map r%u|%s|" \
             "b590 before: surface %u %ux%u bpr %u nz" \
             "b590 after: nz %u/%u content x %u..%u" \
             "b590 sentinel NOT written" \
             "b590 probe NOT run" \
             "b590 M3 band into the COMPOSITOR's surface %u" \
             "b587 M3 surface %u box %u phys 0x%llx" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "b588 drawSurface(%u) entered WITHOUT the draw lock" \
             "lock %u waited %u" \
             "band %ux%u" \
             "op2gt=1" \
             "b561 TEX page 0x%08x" \
             "msm8916 scanout ON %ux%u stride=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the required string \"$t\" -- the build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done

    # ABSENT -- instruments retired by earlier rounds. Requiring them absent is
    # what rejects the previous image if the hash check is ever bypassed.
    # Nothing was retired this round: b603 ADDS a program and four words and
    # removes no code path, so this list is b602's, unchanged.
    for t in "b590 row %u x %u..%u ours %u zero %u sent %u" \
             "b598 READS prog %u texB %u const" \
             "b597 LAYER page %u %ux%u" \
             "b593 DECL #%u" \
             "b593 EMIT #%u" \
             "b593 PAGE #%u" \
             "b591 BAND SCISSOR x %u w %u h %u" \
             "b587 M3 armed: one GPU draw" \
             "b589 M3 band into the COMPOSITOR's surface %u" \
             "b585 F arm %u flush %u off %u c0z 0x%08x" \
             "b583 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 2" \
             "b582 C arm %u c0z 0x%08x expect 0xff%02xffff"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is not b603's code."
            bad=1
        fi
    done

    if (( bad )); then
        return 1
    fi
    echo "    preflight: sha256 matches the ${TAG} build; b603's VAR, LINK and"
    echo "               SCALE lines are IN, b602's CLIP and b601's DRAW/ALPHA"
    echo "               are still IN (at zero -- the neutral values), and the"
    echo "               retired instruments are still ABSENT."
    echo "               cpus=2 + metal=2, op2_gpu=2047, op2gt=1"
    return 0
}

echo "=== b603: the varying ==="
if [[ ! -f "$IMG" ]]; then
    echo "!! $IMG does not exist. Build first."; exit 2
fi
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

# SKIP_ROOTFS: this round changes the KERNEL only. The plugin bundle is the one
# b554 installed and nothing here needs a new rootfs.
for f in tools/op2metal/build.sh; do
    if [[ ! -x "$f" ]]; then
        echo "!! $f is missing"
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: the b554 bundle is present (the plugin that declares + sweeps)"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    # The image is already on the boot partition. Re-sending 10 MB over this
    # link buys nothing and costs a chance of another e000404f.
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
    FLASHED=1
elif ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
else
    FLASHED=1
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
LSZ=$(wc -c < "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)
if (( LSZ < 100000 )); then
    echo "    only ${LSZ} bytes: the boot stopped early, so this is NOT a"
    echo "    capture -- the trap will restore the safe image rather than"
    echo "    leave the phone on a boot that died."
else
    GOTLOG=1
fi

echo
python3 tools/b590-verdict.py "/tmp/${TAG}-live.log"
VRC=$?

echo
echo "=== b603 done. /tmp/${TAG}-live.log is the evidence; docs/11 gets §7.142 ==="
exit $VRC
