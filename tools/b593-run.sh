#!/bin/bash
#
# b593 -- PRINT WHAT THE BAND DECLARES, AND WHAT THE PAGE HOLDS.
#
# WHERE b592 LEFT IT (docs/11 §7.126)
#
#   b592 took the measurement b591 lost, eight times, and it was negative:
#   `BAND SCISSOR x 0 w 0 h 0` on every rep (b591's clear took) and
#   `written x 0..31 y 0..255 (32x256)` on every rep. The band is still 32 px.
#
#   THE FALSIFIER INVERTED, AND THAT IS THE RESULT. The control draw -- into the
#   driver's own 64x64 page, in the same boot, by the same code -- went from
#   `2048/4096` (b590) to `4096/4096` (b592). b591's clear changed the CONTROL
#   and did not change the band, so the shared screen scissor is EXCLUDED by
#   measurement and the band's 32 px belongs to the band's OWN draw. b590's two
#   draws coincided at 32 from two different places, which is why one fix could
#   move one and not the other.
#
# WHAT THIS BOOT CHANGES -- IT ADDS NO BEHAVIOUR, IT PRINTS
#
#   §7.126's table has one side computed from source and the other side absent.
#   This boot fills in both: for the control's submission AND the band's, it
#   prints the geometry word, the five declared values, and the first twelve
#   dwords of the vertex page at the address the fetch names.
#
#   Each value is stored where it is WRITTEN INTO THE RING, not recomputed in a
#   debug block -- a line that says 1242 is then a statement about the stream.
#   The page dump is the half that matters: b589's log line prints
#   `gOP2M3BandW/H`, the ARGUMENTS, while claiming to say "which geometry the
#   page holds". Those are the same number only if the page was built from them.
#
#   Nothing about the draw changes. The eight reps from b592 are kept, because
#   the same reason they were added has not gone away: the console lost b591's
#   single draw and it will lose a single draw again.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   Two `b593 DECL`/`EMIT`/`PAGE` groups per rep: the control first (geom
#   64x64), then the band (geom 1242x256).
#
#   IF THE PAGE HOLDS 1242:  PAGE d0-5 = 00000000 00000000 449B4000 00000000
#                            00000000 43800000  = (0,0) (1242,0) (0,256) as
#                            float32x2 -- so the geometry left drawSurface
#                            correct and the clip is DOWNSTREAM of the ring:
#                            the fetch decode, VFD, or the rasteriser.
#   IF THE PAGE HOLDS 32:    PAGE d2 would read 42000000 (32.0f) and d5
#                            43800000 -- the page was built from something other
#                            than the arguments, and the b589 log line has been
#                            quoting the arguments all along.
#
#   EVERY WORD BELOW WAS COMPUTED, NOT TYPED (b566: a typed 0x27000706 where the
#   kernel wrote 0x27060706). The first draft of this header carried 0x4426C000
#   for 1242.0f -- which is 666.0 -- and 0x00140008 for BUF_INFO; both were
#   caught by running the arithmetic instead of the memory.
#
#     band     fbdim 0x004004da  scr 0x00ff04d9  win 0x00ff04d9
#              rbrc  0x00000260  buf 0x01400008   (1242 x 256, pitch 5120)
#     control  fbdim 0x00100040  scr 0x003f003f  win 0x003f003f
#              rbrc  0x00000020  buf 0x00100008   (64 x 64, pitch 256)
#
#   A field that does not match names itself. That is the whole purpose.
#
#   The band's answer is still `written x 0..1241`, and the panel still an
#   all-cyan top band. This boot does not expect to change either; it exists to
#   say WHERE the 32 comes from.
#
TAG="${1:-b593}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b593-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b593-preflight.strings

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
    # `strings -a out/b592-b1.img` before it was written here. b592's two new
    # lines are the instrument; the rest are inherited from b591/b590 and must
    # still be present, or the image is not the one just built.
    local t
    for t in "b593 DECL #%u geom %ux%u pitch %u numIdx %u idxMax %u verts %u" \
             "b593 EMIT #%u fbdim 0x%08x scr 0x%08x win 0x%08x rbrc 0x%08x buf 0x%08x" \
             "b593 PAGE #%u phys 0x%08x" \
             "b593 PAGE #%u d6-11" \
             "b593 PAGE #%u -- no vertex page mapped" \
             "b592 rep %u of %u at vsync %u" \
             "b592 M3 armed: %u GPU draws" \
             "b591 BAND SCISSOR x %u w %u h %u" \
             "b590 sentinel 0x%08x into rows 0..%u of %u columns" \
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

    # ABSENT -- and the both-directions proof is the marker above: measured with
    # `strings -a out/b592-b1.img` before this runner was written, b592 does NOT
    # carry `b593 DECL #%u` (count 0), so requiring it present rejects b592
    # re-flashed. What is checked absent below is what the last rounds replaced.
    for t in "b587 M3 armed: one GPU draw" \
             "b589 M3 band into the COMPOSITOR's surface %u" \
             "b589 M3 source nz %u -> %u of %u" \
             "b585 F arm %u flush %u off %u c0z 0x%08x" \
             "b583 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 2" \
             "b582 C arm %u c0z 0x%08x expect 0xff%02xffff"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is not b592's code."
            bad=1
        fi
    done

    if (( bad )); then
        return 1
    fi
    echo "    preflight: b593's DECL/EMIT/PAGE lines AND every b592/b591/b590"
    echo "               instrument are IN; b591's one-shot armed line and b589's"
    echo "               two framebuffer lines are OUT. b592-b1.img carries none"
    echo "               of b593's DECL line, so a stale image is rejected."
    echo "               cpus=2 + metal=2, op2_gpu=2047, op2gt=1"
    return 0
}

echo "=== b593: what the band declares, and what the vertex page holds ==="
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
echo "=== b593 done. /tmp/${TAG}-live.log is the evidence; docs/11 gets §7.127 ==="
exit $VRC
