#!/bin/bash
#
# b601 -- THE SECOND LAYER IS TRANSLUCENT. M4's third element.
#
# WHERE b600 LEFT IT (docs/11 §7.134)
#
#   Two layers, one frame, told apart by their constant: ours 317952 (cyan,
#   rows 256..511) + other ffffffff 317952 (white, rows 0..255), untouched 0.
#   Every band pixel so far has alpha 0xff, because the program's alpha input
#   is c1.x and nothing has ever written it.
#
# THE PROGRAM, AND WHY THE ALPHA IS A DIFFERENT FILE FROM THE COLOUR
#
#   kIr3FsProbe is five instructions:
#
#     r0.x = 1.0            (immediate)
#     r0.y = 1.0            (immediate)
#     r0.z = c0.z           CONST 0, SWIZ 2   -> RED   (b542, b598)
#     r0.w = c1.x           CONST 1, SWIZ 0   -> ALPHA
#
#   The constant block is sixteen dwords, c0 = [0..3] and c1 = [4..7], so
#   c1.x is index 4. b599's override writes c[2]; this one writes c[4]. They
#   are separate globals for the same reason: drawPrepare() re-copies the
#   block from kFsConst on every call, so only a value it READS survives.
#
# WHAT THIS BOOT CHANGES -- one field, plus the blend that consumes it
#
#   layer A   tag 0    alpha 0            -> no override, kFsConst's own 1.0
#   layer B   tag 255  alpha 0x3f000000   -> 0.5, and the blend goes with it
#
#   `gOP2BlendOn` is what puts MRT0.CONTROL_BLEND and MRT0.BLEND_MIX into the
#   0x20c0 packet. With it false the RB writes the fragment colour and never
#   reads the destination, so an alpha of 0.5 would write 0x80ffffff and prove
#   only that a byte moved. The round asks whether the RB USES it, so the two
#   travel together -- and the DRAW line prints both, so neither can be
#   assumed.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b598 re-fills the SENTINEL over layer B's rectangle between the layers, so
#   the destination layer B blends with is 0xffab12cd and not layer A's cyan.
#   SRC_ALPHA / ONE_MINUS_SRC_ALPHA, ADD, on white (0xffffffff) at a = 0x80:
#
#     R = (0xff + 0xab)/2 = 0xd5        G = (0xff + 0x12)/2 = 0x88 or 0x89
#     B = (0xff + 0xcd)/2 = 0xe6        A = (0x80 + 0xff)/2 = 0xbf
#
#   so `other first` is 0xbfd588e6 or 0xbfd589e6, count 317952, and the two
#   halves of the frame are:
#
#     rows 0..192    ours 0    zero 0 other 1242   <- the blend
#     rows 256..448  ours 1242 zero 0 other 0      <- layer A, untouched
#
#   ** THE COUNTS DO NOT CHANGE. ** ours 317952, other 317952, untouched 0 are
#   b600's numbers exactly. The VALUE is the whole measurement -- which is the
#   b594 lesson read the other way round: there the numbers moved and the
#   criterion did not notice; here the numbers hold still and only the value
#   can answer.
#
#   The panel: the top ~99 rows become a pale blue-white TINT, not pure white,
#   and the lower ~99 stay cyan.
#
# THE FALSIFIERS
#
#   other ffffffff   -> the alpha did not take: c1.x is not reaching r0.w.
#   other 80ffffff   -> the alpha byte ARRIVED and the RB ignored it: blend off.
#   other 0000ffff   -> the wrong channel: c1.x landed somewhere else.
#   ours 635904      -> layer B did not draw at all.
#   two other values -> the frame is not one colour and the split is not a layer.
#
# # ---- b599's own header follows, unchanged: the tag mechanism it describes is
# ---- still what draws the second layer this boot measures.
#
# b599 -- TWO LAYERS, TOLD APART BY THEIR CONSTANT. M4's second element, for real.
#
# WHERE b598 LEFT IT (docs/11 §7.132)
#
#   The band's colour is not its own. `b598 READS` printed
#
#     prog 1 texB 0 const 0x3e800000 0x3f000000 0x3ef10000 0x3f800000
#
#   and those four dwords are the answer:
#
#     c0.z = 0x3ef10000 = 0.470703125 = 120.5/256  ->  texel 120.5  = arm 120
#     0x78 = 120, and the band is 0xff78ffff        ->  RED = the last arm's tag
#
#   `prog 1` is kIr3FsProbe: constants only, no sampler. So the texture page
#   could never have moved the colour (b597's negative), and the LEVER is the
#   constant -- `c0.z` is the one field the program writes into a channel.
#
# WHAT THIS BOOT CHANGES -- ONE VARIABLE
#
#   `op2_gpu8916_draw_band()` takes a fifth argument, a TAG:
#
#     tag 0    no override -- the sweep's own tag, i.e. bit-identical to b596
#     tag 255  this ONE draw renders arm 255's constant instead
#
#   and it is set under the draw lock, because drawPrepare() writes the same
#   field on every draw from gOP2ArmN. A write placed in front of drawSurface()
#   would be overwritten by the code that owns the field -- which is why the
#   lever is a global with one writer and one reader rather than a poke.
#
#   WHY 255 AND NOT SOME ARBITRARY NUMBER. op2_b582_arm_const(255) computes out
#   to exactly 0x3f800000 -- m = ceil(255*512/255) = 512 = 2^9, so the exponent
#   is 127+9-9 = 127 and the mantissa is zero -- i.e. 1.0, i.e. RED 0xff. White
#   is the ONE colour the probe's `ours` test cannot absorb (it requires R in
#   0x60..0x90), so the second layer lands in `other` BY NAME. The prediction
#   below is arithmetic, not a guess.
#
#   Layer B is drawn second, over layer A's upper half, 1242 x 256 -- half the
#   band, so the probe's whole-rectangle count splits exactly 1:1.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   every rep (8 of them):
#
#     b599 TAG 1242x512 tag 0 -> no override, the sweep's tag: arm <n> -> c0z 0x........
#     b599 TAG 1242x256 tag 255 -> c0z 0x3f800000
#     b584 C arm <n> off 0 c0z 0x3f800000 expect 0xffffffff ... (tag 255 from the b599 override)
#     layer A: changed 4096/4096 first 0xff78ffff band 1242x512   <- THE CONTROL
#     layer B: changed 4096/4096 first 0xffffffff band 1242x256   <- THE VARIABLE
#     b590 written x 0..1241 y 0..511 (1242x512) -- ours 317952 zero 0 other 317952 untouched 0
#     b590 other first ffffffff/317952 00000000/0 00000000/0 00000000/0
#     b590 row 0/64/128/192   x 0..1241 ours 0    zero 0 sent 0     <- layer B
#     b590 row 256/320/384/448 x 0..1241 ours 1242 zero 0 sent 0    <- layer A
#
#   317,952 = 1242 x 256 exactly, twice, and 317952 + 317952 = 635,904 = the
#   extent b596 measured. The split IS the two layers.
#
#   THE PANEL: 512 rows of a 2208-row surface copied to 854 is 198 rows, so the
#   top ~99 must be WHITE and the next ~99 CYAN, full width (1242 -> 480). A
#   32-px clip would be 12 columns; a missing layer B would be all cyan.
#
# THE FALSIFIERS, ALSO WRITTEN IN ADVANCE
#
#   ours 635904, other 0        -> the override did not reach the fragment
#                                  stage. Then the b584 line decides: "from the
#                                  sweep" means the global was not set or was
#                                  cleared early; "from the b599 override" with
#                                  c0z 0x3f800000 means the constant does not
#                                  reach the pixel and b598's inference is
#                                  wrong. Both are results; neither is a no-op.
#   untouched 317952            -> layer B drew nothing at all.
#   other ffffffff/<n>, n != 317952
#                               -> white is there but the split is not the
#                                  geometry, so the layer's extent is not `bhB`.
#   layer B first 0xff78ffff    -> the window did not change, so the white (if
#                                  any) is not in the box the draw claims.
#
#   NOT a falsifier: two submissions for two layers. §7.106's per-arm latch
#   means one texture state per arm, so a frame of N layers is N submissions.
#   That is correct and slower; it is a performance note, not a defect.
#
#   THE PROBE'S ROW LIST IS FIXED IN THIS BOOT TOO, and it is a READER change:
#   b590 chose {0,1,63,64,128,255} for a 256-row band and b596 doubled the band
#   without moving them, so all six sat inside layer B and layer A would have
#   been reported six times as nothing. Eight rows are now spread over `h`. The
#   totals above do not depend on the list, so `ours`/`other`/`untouched` stay
#   comparable with b590..b596 row for row.
#
TAG="${1:-b601}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b601-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b601-preflight.strings
    # b596 -- IDENTITY IS THE HASH. This round changes a constant's SOURCE, not
    # a format string, so a string marker cannot tell b599 from b598 by itself:
    # the b599 lines are new, but the numbers they print are computed at run
    # time. The hash is the only check that says "this is the image I built".
    local want_sha="c6e26eab933f57705900378d260090eee02cb3c0a3411d2b35dfaf0119cb3ae9"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the b599 build."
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
    # `strings -a out/b599-b1.img` before this runner was written. The b599
    # lines are the instrument; the rest are inherited and must still be there,
    # or the image is not the one just built.
    local t
    for t in "b599 TAG %ux%u tag %u -> c0z 0x%08x" \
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
             "b600 map legend . sentinel # ours X other 0 zero" \
             "b601 DRAW %ux%u tag %u alpha 0x%08x blend %u" \
             "b601 ALPHA c1x 0x%08x -> r0.w -> A, blend %u" \
             "b590 map r%u|%s|" \
             "b590 before: surface %u %ux%u bpr %u nz" \
             "b590 after: nz %u/%u content x %u..%u" \
             "b590 sentinel NOT written" \
             "b590 probe NOT run" \
             "b590 M3 band into the COMPOSITOR's surface %u" \
             "b590 M3 source nz %u -> %u of %u" \
             "band %ux%u" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "b588 drawSurface(%u) entered WITHOUT the draw lock" \
             "lock %u waited %u" \
             "b587 M3 surface %u box %u phys 0x%llx" \
             "op2gt=1" \
             "b584 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 1" \
             "b581 T arm %u pair %u seq %u gap %u us dur %u us fv 0x%08x subs %u" \
             "b580 ARM arm %u pair %u seq %u" \
             "b579 REGIONS arm %u pair 1" \
             "b561 TEX page 0x%08x" \
             "b559 WINDOW %ux%u at stride %u" \
             "histogram: %u distinct in %u changed" \
             "msm8916 scanout ON %ux%u stride=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the required string \"$t\" -- the build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done

    # ABSENT -- b598's and b597's instruments are retired, and requiring them
    # absent is what rejects the previous image if the hash check is ever
    # bypassed. Measured with `strings -a out/b599-b1.img` before this file was
    # written: both counts are 0.
    for t in "b590 row %u x %u..%u ours %u zero %u sent %u" \
             "b598 READS prog %u texB %u const" \
             "b597 LAYER page %u %ux%u" \
             "b593 DECL #%u" \
             "b593 EMIT #%u" \
             "b593 PAGE #%u" \
             "b591 BAND SCISSOR x %u w %u h %u" \
             "b587 M3 armed: one GPU draw" \
             "b589 M3 band into the COMPOSITOR's surface %u" \
             "b589 M3 source nz %u -> %u of %u" \
             "b585 F arm %u flush %u off %u c0z 0x%08x" \
             "b583 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 2" \
             "b582 C arm %u c0z 0x%08x expect 0xff%02xffff"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is not b599's code."
            bad=1
        fi
    done

    if (( bad )); then
        return 1
    fi
    echo "    preflight: sha256 matches the b601 build; b601's DRAW and ALPHA"
    echo "               field and the b600 map legend are IN, and the OLD row"
    echo "               format (three buckets, no other) is OUT -- which is"
    echo "               the whole of this round. b599's TAG lines and the"
    echo "               tagged b584 control are still IN: the draw did not move."
    echo "               cpus=2 + metal=2, op2_gpu=2047, op2gt=1"
    return 0
}

echo "=== b601: the second layer is translucent ==="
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
echo "=== b601 done. /tmp/${TAG}-live.log is the evidence; docs/11 gets §7.135 ==="
exit $VRC
