#!/bin/bash
#
# b598 -- THE SENTINEL GOES BETWEEN THE LAYERS, AND THE DRAW SAYS WHAT IT READS.
#
# WHERE b597 LEFT IT (docs/11 §7.131)
#
#   The second layer ran on 8/8 reps (`LAYER page 1 1242x256`, `band 1242x256`
#   in its GPU line) and reported `changed 0/4096`. That number is produced by
#   TWO different worlds:
#
#     page B rendered the same cyan layer A had already written there, or
#     the draw wrote nothing at all.
#
#   The sentinel fill was before layer A, so layer B's rectangle was already
#   cyan when B ran. An instrument built to notice a colour that is NOT there
#   cannot notice a draw that reproduces the colour that IS. That was my defect.
#
# WHAT THIS BOOT CHANGES -- TWO THINGS, BOTH INSTRUMENTS
#
#   1. B's rectangle is re-filled with the sentinel AFTER layer A and BEFORE
#      layer B. Nothing about either draw changes; only the order of the fill.
#      Now `changed` is decisive:
#         B writes cyan     -> changed 4096/4096 (cyan replaced the sentinel)
#         B writes nothing  -> changed 0/4096   (the sentinel survives)
#      and the probe agrees: ours 635904 / untouched 0  vs  ours 317952 /
#      untouched 317952.
#
#   2. The layer-B draw prints what it actually reads:
#         b598 READS prog <p> texB 1 const <c0> <c1> <c2> <c3>
#      b597 excluded three colour sources by elimination -- kIr3FsProbe gives
#      0xffbfffff, page A is green alpha 0x80, page B is magenta, the band is
#      0xff78ffff and is none of them. Three exclusions is one short of a
#      mechanism; these four numbers are the mechanism.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b597 LAYER page 1 1242x256                      every rep
#   b598 READS prog <p> texB 1 const <c0..c3>       every rep
#   layer B's GPU line: changed 4096/4096 band 1242x256   <- IF IT WRITES
#   b590 written ... ours 635904 zero 0 other 0 untouched 0
#
#   The two-valued outcome is the point, and both values are results:
#
#     changed 4096/4096, untouched 0   -> layer B DID write, in cyan, so the
#                                         page switch is simply not the colour
#                                         source and `const` names the real one
#     changed 0/4096, untouched 317952 -> layer B wrote nothing at all, and
#                                         b597's `changed 0` was a silent
#                                         no-op rather than a silent success
#
#   I will not predict which. b597 already showed the page is not the colour
#   source, and the reason is in the four numbers this boot prints -- guessing
#   it now would be the b590 error, an attribution ahead of the measurement.
#
#   If `const` carries 0x78 in any position, the band is a constant and no page
#   can move it; if `prog` is the sampler, the page is the question again and
#   the answer is in the descriptor. Either way the next boot is decided by
#   these four numbers rather than by another theory.
#
TAG="${1:-b598}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b598-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b598-preflight.strings
    # b596 -- THIS ROUND PRINTS NOTHING NEW, SO THE IMAGE IS IDENTIFIED BY ITS
    # HASH. b595 changed 256 to 512 in one #define: the vertex page, fbdim,
    # both scissors and the pitch are all derived from it, so there is no new
    # string to require and no old one to require absent. A string-marker
    # preflight would pass b595 and b596 alike -- and a capture of the wrong
    # one would look like a 256-row result, which is exactly the finding this
    # boot is trying to distinguish from a 512-row one.
    local want_sha="3e26da949db8309c453f08867f54d018a63c7360abbd1ac781cf8a000d75b476"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the b598 build."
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
    # `strings -a out/b593-b1.img` before it was written here. b593's new
    # lines are the instrument; the rest are inherited from b591/b590 and must
    # still be present, or the image is not the one just built.
    local t
    for t in "b598 READS prog %u texB %u const" \
             "b597 LAYER page %u %ux%u" \
             "b592 rep %u of %u at vsync %u tick %llu" \
             "b594 BAND PLAIN geom %ux%u pitch %u" \
             "b592 M3 armed: %u GPU draws" \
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
    # carry `b594 BAND PLAIN` (count 0), so requiring it present rejects b593
    # re-flashed. What is checked absent below is what the last rounds replaced.
    for t in "b593 DECL #%u" \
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
            echo "!! $img still carries \"$t\" -- this is not b595's code."
            bad=1
        fi
    done

    if (( bad )); then
        return 1
    fi
    echo "    preflight: sha256 matches the b597 build, b597's LAYER line is IN,"
    echo "               and every b595/b594/b592/b590 line is IN."
    echo "               b595's tick-bearing rep line, b594's BAND PLAIN, and"
    echo "               every b592/b590 measurement are IN; b593's DECL/EMIT/PAGE"
    echo "               and b591's BAND SCISSOR are OUT, which is the retirement."
    echo "               b595-b1.img has a different sha256, so the previous"
    echo "               image is rejected by identity rather than by content."
    echo "               cpus=2 + metal=2, op2_gpu=2047, op2gt=1"
    return 0
}

echo "=== b598: can the instrument tell a silent write from no write ==="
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
echo "=== b598 done. /tmp/${TAG}-live.log is the evidence; docs/11 gets §7.132 ==="
exit $VRC
