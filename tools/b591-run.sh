#!/bin/bash
#
# b591 -- ONE LINE: THE SCISSOR THE OVERLAP TEST LEAVES BEHIND.
#
# WHERE b590 LEFT IT (docs/11 §7.124)
#
#   The band is 32 px of a 1242-px quad, and the boot measured it four ways that
#   agree: `written x 0..31 y 0..255` = 8192 px, all 0xff78ffff; 309,760 px of
#   the sentinel untouched and 0 px black (so P1, not P3); the GPU's own
#   `changed 2048/4096` = 32 x 64 exactly; and the panel -- "cyan vertical bar
#   at the top left, purple/magenta 90% to the end" -- the violet being the
#   sentinel, which proves the 1242 -> 480 copy carries the FULL width.
#
#   THE FALSIFIER WAS IN THE SAME SUBMISSION. The control draw, into the
#   driver's own 64x64 page at pitch 256, read `changed 2048/4096` too. A clip
#   that is identical on a 1242-wide surface and a 64-wide one cannot be a
#   property of either: it is the STATE. And the only per-draw state here that
#   bounds x is GRAS_SC_SCREEN_SCISSOR, written from gOP2C3ScissorW.
#
#   That global is set to A306_OVERLAP_SPLIT (32) by the overlap test's second
#   draw (:21372) and was cleared ONLY on its failure path (:21377). On success
#   it outlived its draw, and the last submission before the band was exactly
#   that one -- `arm 120 pair 1`. 120 of the sweep's 122 draws into surface 2
#   read `changed 2048/4096 box r0-63 c0-31`, which is this scissor working as
#   designed; the 121st was the band, which never asked for it.
#
# WHAT THIS BOOT CHANGES -- ONE STATEMENT
#
#   gOP2C3ScissorW = 0U after the pair draws, at the leak. Not in the band's
#   entry: the leak is that line's fault, and a draw must not leave state the
#   next draw did not ask for. Every caller sets all three before its own draw,
#   so this is inert for the sweep -- which is what this boot re-measures
#   rather than assumes.
#
#   Also carried, because they are provably inert and their absence would
#   confound the reading: b590's `ours` predicate had R and B swapped (byte 0
#   is B, byte 2 is R), so the band's 8192 cyan pixels were counted as `other`
#   and printed as `other first ff78ffff/8192`. The predicate is fixed here;
#   the bucket changes, the extent cannot.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   scissor line      x 0 w 0 h 0  -- the override is clear
#   written           x 0..1241 y 0..255, ours 317952, zero 0, other 0,
#                     untouched 0 (the band covers the whole sentinel)
#   changed           4096/4096, and the control still 2048/4096 -- the
#                     control is a 64x64 target and the band's own clip is
#                     gone from it too, which is the pair's business and not
#                     the band's
#   panel             an ALL-CYAN top band, 480 x ~99, and NO violet anywhere
#
#   If `written` is still 32 px while the scissor line reads 0, then the clip is
#   not the scissor and the next candidates are the vertex x and the rasteriser
#   state that b590 could not separate. That is the outcome that would cost the
#   most and teach the most.
#
TAG="${1:-b591}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b591-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b591-preflight.strings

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
    for t in "b591 BAND SCISSOR x %u w %u h %u" \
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

    # ABSENT -- b591 removes NO string, so the both-directions proof here is
    # the marker above: "b591 BAND SCISSOR x %u w %u h %u" is NOT in
    # out/b590-b1.img (measured with `strings -a` before this runner was
    # written), so requiring it present rejects b590 re-flashed. What is still
    # checked absent is everything the last three rounds replaced, because a
    # preflight that only ever adds checks stops being a test.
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
    echo "    preflight: b591's scissor line AND every b590 probe line are IN;"
    echo "               b589's two framebuffer lines, b585's flush skip and"
    echo "               b583's duplicate load are OUT. b590-b1.img does not"
    echo "               carry the scissor line, so a stale image is rejected."
    echo "               cpus=2 + metal=2, op2_gpu=2047"
    return 0
}

echo "=== b591: the scissor the overlap test leaves behind -- cleared at the leak ==="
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
    # The image is already on the boot partition (the last run flashed it and
    # the boot died in CPU1 bring-up, not in the flash). Re-sending 10 MB over
    # this link buys nothing and costs a chance of another e000404f.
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
echo "=== b591 done. /tmp/${TAG}-live.log is the evidence; docs/11 gets §7.125 ==="
exit $VRC
