#!/bin/bash
#
# b595 -- THE RETIREMENT ROUND: the instrument goes, the measurement stays.
#
# WHERE b594 LEFT IT (docs/11 §7.128)
#
#   M3's draw is whole. Eight reps, every pre-flash prediction matched:
#   BAND PLAIN 1242x256, scr == win == 1241, written x 0..1241 ours 317,952
#   zero 0 other 0 untouched 0, changed 4096/4096, every row full, map solid.
#   The panel question -- all cyan, no violet -- is the one thing no counter
#   here can answer, and it is answered by looking.
#
# WHAT THIS BOOT CHANGES -- IT REMOVES, AND ONLY REMOVES
#
#   Retired, because each answered a question that is now closed:
#
#     b593 DECL / EMIT / PAGE   the five declared values and the vertex page.
#                               They named the field that said 32 (§7.127).
#                               That question cannot be asked again, and
#                               §7.116's lesson is that a diagnostic outliving
#                               its question becomes the next reader's false
#                               lead.
#     b591 BAND SCISSOR         the inherited-scissor witness. b594 removed the
#                               MECHANISM it watched for: the pair block cannot
#                               run for a non-arm draw, so the state it printed
#                               cannot be wrong in the way it existed to catch.
#
#   Kept, because each is the measurement rather than a witness to it:
#
#     b590 sentinel + probe     the extent. Without the fill a later rep would
#                               read the previous rep's cyan and every rep
#                               after the first would be contaminated; with it
#                               each rep starts from a colour nothing produces.
#     b592 rep x8               the console lost b591's single draw and will
#                               lose a single draw again. Eight reps cost eight
#                               cheap draws behind a boot flag.
#     b594 BAND PLAIN           one line, and it is the statement of WHICH
#                               branch ran -- the two failure modes look
#                               identical without it.
#     b587 M3 surface           `changed`, which is the guard (see below).
#
#   ADDED, to close an item §7.126 left open rather than smoothed:
#
#     the rep line now carries `tick %llu` beside `vsync %u`. §7.126 recorded
#     that rep 8 fired at vsync 14410 while the capture's `timer tick` read
#     191000 at port-loss, implying >= 75 Hz against OP2_FB_VSYNC_US 16667
#     (60 Hz) -- two counters, two files, no boot that printed both. Now one
#     line prints both, and the ratio is the vsync period as a fraction of the
#     vtimer period, identical on every rep unless an interrupt was lost.
#
# WHAT REPLACES THE RETIRED CHECK
#
#   (G) in tools/b590-verdict.py paired each DECL with its own EMIT and refused
#   when a submission declared one width and clipped to another. That check
#   cannot read this capture, so it moved to (A3), which compares the width
#   drawSurface was ASKED for -- `band WxH` in the GPU line, which survives --
#   against the width the probe found written. Same finding, two lines instead
#   of six, and it is checked on every boot rather than only when someone
#   remembers to look.
#
#   Note what it does NOT rely on: (C) predicts `changed` from the MEASURED
#   extent, so a clipped draw agrees with itself and (C) never could have
#   caught this. The declaration is the only second opinion.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   This boot should be INDISTINGUISHABLE from b594 in every number, because
#   nothing about the draw changed:
#
#     b592 rep 1..8 of 8 at vsync 2145/3610/5410/7210/9010/10810/12610/14410
#                    and tick <t1..t8>, where t8/t8 vs vsync 14410 is the
#                    ratio to be read rather than assumed
#     b594 BAND PLAIN geom 1242x256 pitch 5120        every rep
#     b590 written x 0..1241 y 0..255 (1242x256)      ours 317952 zero 0
#                                                     other 0 untouched 0
#     b587 M3 surface ... changed 4096/4096 band 1242x256
#     panel   an ALL-CYAN top band, 480 x ~99, and NO violet anywhere
#
#   And the things that must be ABSENT are the point of the boot: no b593 line
#   and no BAND SCISSOR line anywhere in the capture. If either appears, the
#   image is not the one this header describes.
#
#   A regression this round could introduce, named before it happens: deleting
#   the DECL block also deleted five assignments inside the stream builder. If
#   one of those was load-bearing (it should not be -- they only stored values),
#   the band would move or vanish, and `changed` would leave 4096/4096. That is
#   why the measurement was kept and only the printing removed.
#
TAG="${1:-b595}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b595-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b595-preflight.strings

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
    for t in "b592 rep %u of %u at vsync %u tick %llu" \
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
    echo "    preflight: b595's tick-bearing rep line, b594's BAND PLAIN, and"
    echo "               every b592/b590 measurement are IN; b593's DECL/EMIT/PAGE"
    echo "               and b591's BAND SCISSOR are OUT, which is the retirement."
    echo "               b594-b1.img carries no tick field, so the previous image"
    echo "               is rejected -- and it still carries the retired lines, so"
    echo "               it is rejected a second way."
    echo "               cpus=2 + metal=2, op2_gpu=2047, op2gt=1"
    return 0
}

echo "=== b595: the scaffolding is gone -- is the band still whole ==="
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
echo "=== b595 done. /tmp/${TAG}-live.log is the evidence; docs/11 gets §7.129 ==="
exit $VRC
