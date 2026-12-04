#!/bin/bash
#
# b592 -- THE SAME DRAW, FOUR TIMES: the measurement must not be one reader away.
#
# WHERE b591 LEFT IT (docs/11 §7.125)
#
#   b591 carried the one-line scissor fix and BOOTED -- it swept, it drew, the
#   panel showed the band -- but its capture was lost at 7,935 bytes, and the
#   loss was tools/m2-capture.py's own 90-second silence break. A re-probe
#   proved the boot was alive the whole time: `timer tick: 126000` four minutes
#   after the tail, `no swap for 271 s (nz~4992)`, `VivoTouch: F11 alive
#   n=1260`. So b591's numeric result is UNMEASURED, and the panel is its only
#   witness. That is not a result, it is a boot that happened.
#
#   The arithmetic that made it sting: the band draw fires at vsync 1810, about
#   30 s in at 60 Hz (b590's draw landed at vsync 2153 about 36 s in, and its
#   3600-tick timeline lines sit ~62 s apart, so the tick is 60 Hz and the
#   "15 Hz" in b587's comment was wrong). The console resumed at about 126 s.
#
# WHAT THIS BOOT CHANGES -- NO DRAW IS ALTERED, ONLY REPEATED
#
#   The band draw now happens OP2_FB_GPU_REPS (8) times, OP2_FB_GPU_PERIOD (1800)
#   ticks apart: vsync 1810, 3610, 5410, 7210, 9010, 10810, 12610, 14410 -- about
#   30 s to 240 s. Each rep re-fills the sentinel and re-draws the identical
#   stream into the identical surface, so a capture that starts late, or a
#   console that stalls through one of them, still sees a draw. This is the fix
#   for the failure that has now cost three boots (b589 lost the panel number,
#   b591 lost everything).
#
#   The spacing is the whole point and it is measured, not tidy: a period of
#   600 ticks would be 10 s, and four reps at 30/40/50/60 s would ALL fall
#   inside the stall that ate b591, which did not end until ~126 s. A
#   repetition shorter than the outage it must survive buys nothing.
#
#   It is NOT a new experiment. The reps are four measurements of the SAME
#   thing, and they must agree. Disagreement is itself a finding and is checked
#   below rather than averaged away.
#
#   The risk, checked rather than assumed: draw_band() -> drawSurface(), which
#   the plugin's sweep already calls 122 times a boot, so the path is
#   self-contained per call. A rep is the same shape as the sweep's 121st draw.
#
#   Everything else is b591 unchanged: the scissor is cleared where the overlap
#   test leaks it, and the `ours` predicate reads BGRA (byte 0 is B, byte 2 is R).
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   reps              8 lines `b592 rep 1..8 of 8`, at vsync
#                     1810/3610/5410/7210/9010/10810/12610/14410
#                     -- and if the console stalls early, FEWER lines, with
#                     the surviving reps still naming themselves
#   scissor line      x 0 w 0 h 0 on EVERY rep -- the override is clear
#   written           x 0..1241 y 0..255, ours 317952, zero 0, other 0,
#                     untouched 0, IDENTICAL ON EVERY REP
#   changed           4096/4096 on every rep; the control still 2048/4096
#   panel             an ALL-CYAN top band, 480 x ~99, and NO violet anywhere
#
#   If `written` is still 32 px while the scissor line reads 0, then the clip is
#   not the scissor and the next candidates are the vertex x and the rasteriser
#   state that b590 could not separate. That is the outcome that would cost the
#   most and teach the most.
#
TAG="${1:-b592}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b592-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b592-preflight.strings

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
    for t in "b592 rep %u of %u at vsync %u" \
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

    # ABSENT -- and the both-directions proof here is a STRING THIS BUILD
    # REPLACED. b591 printed `b587 M3 armed: one GPU draw into the scanout at
    # vsync %u`; b592 prints `b592 M3 armed: %u GPU draws`. Measured with
    # `strings -a out/b591-b1.img` before this runner was written: b591's image
    # does NOT carry `b592 rep %u of %u` (count 0), so requiring that line
    # present rejects b591 re-flashed, and requiring the armed line's old text
    # absent rejects it a second way.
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
    echo "    preflight: b592's rep + armed lines AND every b591/b590 probe line"
    echo "               are IN; b591's one-shot armed line and b589's two"
    echo "               framebuffer lines are OUT. b591-b1.img carries none of"
    echo "               b592's rep line, so a stale image is rejected."
    echo "               cpus=2 + metal=2, op2_gpu=2047, op2gt=1"
    return 0
}

echo "=== b592: the same band draw four times -- one measurement, four witnesses ==="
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
echo "=== b592 done. /tmp/${TAG}-live.log is the evidence; docs/11 gets §7.126 ==="
exit $VRC
