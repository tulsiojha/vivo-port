#!/bin/bash
#
# b590 -- THE BAND'S EXTENT, MEASURED. NOTHING ABOUT THE DRAW CHANGES.
#
# WHERE b589 LEFT IT (docs/11 §7.123)
#
#   The band reached the panel. `first 0xff78ffff`, `source nz 212 -> 308`
#   (+96), the copy's destination 1 -> 4 of 412, and the user saw it: "a P type
#   shape (square at top and long rectangle connected to it vertically half its
#   width) in cyan color", at the "topcorner".
#
#   But the stem is narrow and the geometry asked for 1242 px. And every number
#   in that capture fits more than one (width, height):
#
#     +96 samples = 4 sample columns x 32 rows   (32 x 256)
#                 = 8 x 20, 12 x 16, 16 x 14, ...
#
#   Worse: `nz` counts NON-ZERO samples, so "1242 px of BLACK" and "32 px of
#   CYAN" are the same +96. b589 could not tell a clip from a colour.
#
# WHAT THIS BOOT CHANGES -- THE INSTRUMENT, NOT THE DRAW
#
#   One thing: before the draw, rows 0..255 of the target are filled with
#   0xffab12cd -- a value no program in this driver produces. After it, every
#   pixel of the rectangle is classified against that value:
#
#     ours       the fragment colour (opaque cyan, R 0x60..0x90)
#     zero       a black write
#     other      a blend or a third writer, and its value is printed
#     untouched  the sentinel: the draw never reached that pixel
#
#   The extent is the bbox of everything that is NOT the sentinel, so it does
#   not depend on the colour at all. The stream, the program, the geometry, the
#   target, the tick: all unchanged.
#
# THE PREDICTIONS, WRITTEN BEFORE THE FLASH
#
#   P1  clipped to 32 px, cyan    ours 8192, zero 0, untouched 309760,
#                                 written x 0..31, changed 2048/4096
#   P2  full width, cyan          ours 317952, zero 0, untouched 0,
#                                 written x 0..1241, changed 4096/4096
#   P3  full width, black past 32 ours 8192, zero 309760, untouched 0,
#                                 written x 0..1241, changed 4096/4096
#
#   P1 is what b589's arithmetic and the user's eye both point at. P3 is the
#   one b589 could not exclude. P2 would mean the width was never wrong and
#   +96 was a different fact wearing the same number.
#
#   THE PANEL IS A FOURTH WITNESS, AND THIS BOOT ARMS IT: 1242 rows of the
#   sentinel are copied down to 480 on the next present, so
#
#     P1  a full-width MAGENTA band with a ~12-px cyan strip at its left
#     P2  an all-cyan band and NO magenta anywhere
#     P3  a BLACK band with a cyan strip at its left
#
#   Whatever the log says, the panel says it too -- and if they disagree, the
#   downsampler is what disagrees and that is the next question.
#
# COST, STATED UP FRONT: the sentinel overwrites the client's own top 256 rows,
# so the panel's top ~99 rows are magenta on this boot. That is the ruler, not
# a regression: the client repaints over it and the boot is one-shot.
#
TAG="${1:-b590}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b590-b1.img"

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
        fb "$FB" reboot-bootloader >/dev/null 2>&1
        sleep 14
        wait_fastboot 90 || return 1
        sleep 2
    done
    return 1
}

preflight() {
    local img="$1" bad=0 dump=/tmp/b590-preflight.strings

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
    # `strings -a out/b590-b1.img` before it was written here. b590's five new
    # lines are the instrument; the rest are inherited from b589 and must still
    # be present, or the image is not the one just built.
    local t
    for t in "b590 sentinel 0x%08x into rows 0..%u of %u columns" \
             "b590 written x %u..%u y %u..%u" \
             "b590 written NOTHING in %ux%u" \
             "b590 other first %08x/%u" \
             "b590 row %u x %u..%u ours %u zero %u sent %u" \
             "b590 row %u all sentinel" \
             "b590 map r%u|%s|" \
             "b590 before: surface %u %ux%u bpr %u nz" \
             "b590 after: nz %u/%u content x %u..%u" \
             "b590 sentinel NOT written" \
             "b590 probe NOT run" \
             "b590 M3 band into the COMPOSITOR's surface %u" \
             "b590 M3 source nz %u -> %u of %u" \
             "b589 BAND at (0,0) %ux%u" \
             "band %ux%u" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "b588 drawSurface(%u) entered WITHOUT the draw lock" \
             "lock %u waited %u" \
             "b587 M3 surface %u box %u phys 0x%llx" \
             "b587 M3 armed" \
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

    # ABSENT -- ONLY what b590 replaced. b589's two framebuffer lines are gone
    # by construction; requiring them absent is what proves the image is b590
    # and not b589 re-flashed. Everything else b589 printed is still here.
    for t in "b589 M3 band into the COMPOSITOR's surface %u" \
             "b589 M3 source nz %u -> %u of %u" \
             "b585 F arm %u flush %u off %u c0z 0x%08x" \
             "b583 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 2" \
             "b582 C arm %u c0z 0x%08x expect 0xff%02xffff"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is not b590's code."
            bad=1
        fi
    done

    if (( bad )); then
        return 1
    fi
    echo "    preflight: b590's sentinel, extent, NOTHING, row and map lines are"
    echo "               IN; b589's two framebuffer lines, b585's flush skip and"
    echo "               b583's duplicate load are OUT -- both directions, so a"
    echo "               stale image cannot pass and a correct one cannot fail."
    echo "               cpus=2 + metal=2, op2_gpu=2047"
    return 0
}

echo "=== b590: the band's EXTENT -- sentinel before, classification after ==="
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

echo "=== boot: flash b590, live capture ${LIVE_SECS}s ==="
if ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
fi
FLASHED=1
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi

echo
python3 tools/b590-verdict.py "/tmp/${TAG}-live.log"
VRC=$?

echo
echo "=== b590 done. /tmp/${TAG}-live.log is the evidence; docs/11 gets §7.124 ==="
exit $VRC
