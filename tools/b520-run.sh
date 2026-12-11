#!/bin/bash
#
# b520: WHAT DOES A BIND SAY THAT THE DRAWING SUBMISSION NEVER SAYS?
#
# WHAT b519 SETTLED -- THE TRANSPORT WAS NOT THE ANSWER
#
#   Arms 8 and 9 emitted an INDIRECT shader load from a page holding 0.5 and
#   again from one holding 0.25 (the log shows both: "b519 arm 8 FS shader load
#   INDIRECT 5 inst from 0xb1983000 (prog 1)" and "(prog 2)"), retired 4/4, and
#   both boxes stayed 0xffffffff. Arm 6, in the same boot, still read
#   0x0000ffff -- so the constant path was live while the shader load was not.
#
#   CP_LOAD_STATE type SHADER does not load a program on this part, in EITHER
#   transport. And that asymmetry is the normal shape of the hardware:
#
#       the constant file   re-read per draw     (arm 6, every boot)
#       the program         loaded at BIND time  (nothing in a draw replaces it)
#
#   So the question stops being "which packet" and becomes "what does a bind
#   declare that this stream never declares".
#
# stateProbe() WRITES SEVEN THINGS THE DRAWING SUBMISSION WRITES NONE OF
#
#   HLSQ_VS/FS_CONTROL   CONSTLENGTH, CONSTSTARTOFFSET, INSTRLENGTH
#   SP_FS_CTRL_REG0 d0   THREADMODE, INSTRBUFFERMODE, ALUSCHMODE,
#                        the register footprints, SHADERLENGTH
#   SP_FS_CTRL_REG0 d1   CONSTLEN, CONSTFOOTPRINT
#   SP_FS_LENGTH_REG     the same instruction count again
#   SP_FS_PVT_MEM        three dwords of private-memory control
#   HLSQ_CONTROL_0       ... this one IS written every draw
#   the four uploads     ... b519 says these are not the program
#
#   The address pair is not in that list, and b517 proved it safe. So it is the
#   base, and each arm adds ONE declaration to it:
#
#   10  + HLSQ_VS/FS_CONTROL, both dwords, the init stream's values
#   11  + SP_FS_CTRL_REG0, all three dwords, the init stream's values
#   12  + both
#   13  + the WHOLE op2_c3_shader_bind, then the address pair again
#
#   Every value is COPIED from the init stream rather than re-derived: this boot
#   varies WHICH group, and re-deriving the values would put a second variable
#   inside each arm.
#
# WHY ARM 13 RE-WRITES THE ADDRESS PAIR
#
#   op2_c3_shader_bind points the FS at the SHARED page, whose +984 holds
#   kIr3MovOne -- so a bind that worked and a bind that did nothing would both
#   read 0xffffffff. Its colour would mean nothing. Re-writing the pair after it
#   leaves the FS reading the 0.5 page, which makes the arm falsifiable.
#
#   It is last because it is the one b344 saw wedge the pipe (`fences 2/4`), and
#   a wedge there must not cost the twelve arms before it.
#
# THE FOURTEEN ARMS
#
#   0  page@984=0.5  upload=1.0        baseline, known white
#   1  upload=0.5    page@984=1.0      b515's arm
#   2  both=0.5                        b515's control
#   3  own page, no bind               b516's arm 3
#   4  shared page offset 0            b516's arm 4
#   5  own page + the two registers    b517's arm 5
#   6  CONST@128                       the constant path's liveness check
#   7  + shader load DIRECT            b518's arm 7
#   8  + shader load INDIRECT          b519's arm 8
#   9  + INDIRECT, name fo2 (0.25)     b519's arm 9
#   10 + HLSQ stage control            <-- this boot
#   11 + SP_FS_CTRL_REG0               <-- this boot
#   12 + both                          <-- this boot
#   13 + the whole bind                <-- this boot, last, the risky one
#
#   Arm 6 must still read 0x0000ffff. It is the boot's own proof that the
#   constant path is alive in THIS image; without it a white arm 10 would be
#   indistinguishable from a broken constant load.
#
# WHAT FAILURE LOOKS LIKE
#
#   arm 10 or 11 or 12 MATCH (0x80808080)  -> the declaration group that did it
#       is what makes the SP reload, and F4b-2a closes on that group.
#   arm 12 MATCH but 10 and 11 do not      -> the two are needed together, which
#       is what a bind is: one consistent description of the program.
#   arm 13 MATCH, 10-12 white              -> it is not the declarations but
#       something else in the bind: PVT memory, the uploads, or their order.
#   arm 13 under 4/4                        -> b344's wedge reproduces, and it
#       is now inside a bind whose other four groups are known safe.
#   arm 6 not 0x0000ffff                    -> this image is not comparable with
#       b519 and nothing else in the boot means what it says.
#
# EVERY COUNT IS DOUBLED: the plugin's -commit runs once per process and two
# load it (SpringBoard and backboardd), so 14 arms give 30 arm lines. b518 and
# b519 both did this, with both runs agreeing on every arm.
#
# THE CMDLINE IS b513..b519's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b520}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b520-b1.img"
FB=~/Downloads/vivo_fastboot/fastboot
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i out
    for i in $(seq 1 "${1:-400}"); do
        # NOT `fb devices | grep -q .`: grep -q exits at the first match,
        # closing the pipe, fastboot takes SIGPIPE, and under `set -o pipefail`
        # the pipeline reports failure while the device is right there.
        if out=$(fb "$FB" devices 2>/dev/null) && [ -n "$out" ]; then
            return 0
        fi
        sleep 1
    done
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

# Every alternative is a substring of RENDERED text, not a format string.
SHOW='b520 arm \|FS shader load INDIRECT\|FS re-bind (arm \|OP2 METAL: F4b-2a\|OP2 KMD: F4b-2a\|OP2 METAL: F4b-2a: arm \|OP2 FB: b512\|OP2 FB: msm8916\|OP2 FB: copy \|OP2 FB TL\|OP2 FB GEO\|OP2 FB SRC\|OP2 FB: now showing\|OP2 KMD: draw \|OP2 KMD: fill \|DISPLAY HAND-OFF\|booted to homescreen\|panic\|Panic\|assertion failed\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b520-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    # metal=2 must stay: without it the accelerator names AGXMetalA8 and our
    # bundle is never looked at, so the boot would differ from b513 in the
    # SpringBoard path as well as in the submission path.
    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- our bundle would never be loaded"
        bad=1
    fi
    # The bands must stay ABSENT: they paint over every composited frame, and
    # this round's readout is the panel showing the shaded box change shade.
    # (The kernel still contains the string "op2fb_bands" -- that is the
    # boot-arg NAME passed to PE_parse_boot_argn, not the cmdline.)
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! $img carries op2fb_bands=1 -- the test bands would paint over"
        echo "   every frame and the panel could not show the shaded box."
        bad=1
    fi
    # cpus=2 is LOAD-BEARING, not a budget line: without it the kernel brings up
    # CPUs 2 and 3, and `arm_cpu_init(): cpu 3 online` is followed within the
    # same second by a hard reset with no panic and the serial cut mid-word.
    # b512's first packaging dropped cpus=2 for 15 bytes and boot-looped every
    # 6 s for 12 sessions. b511 (cpus=2): `cpu 3 online` 0 times. b512: 6.
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! $img does NOT carry cpus=2 -- CPUs 2 and 3 will come up,"
        echo "   `cpu 3 online` will be followed by a hard reset, and the phone"
        echo "   will boot-loop at ~6 s with no panic line to read."
        bad=1
    fi

    # The flags are not the variable this round, but a wrong bitmask silently
    # removes the GPU ladder and then the boot measures something else. Derived
    # from the #defines, asserted bit by bit BY NAME.
    local want=$(( (1<<0) | (1<<1) | (1<<2) | (1<<3) | (1<<4) | (1<<5) | \
                  (1<<6) | (1<<7) | (1<<8) | (1<<9) | (1<<10) ))
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ -z "$gpuarg" ]]; then
        echo "!! $img carries no op2_gpu= at all."; bad=1
    else
        if (( gpuarg != want )); then
            echo "!! op2_gpu=$gpuarg but b513 ran $want"
            echo "   = ON|TUNE|VBIF|TZ|SEC|CB|RING|IB|PIPE|STATE|DRAW."
            bad=1
        fi
        local -a bitname=( "ON:0" "TUNE:1" "VBIF:2" "TZ:3" "SEC:4" "CB:5" \
                           "RING:6" "IB:7" "PIPE:8" "STATE:9" "DRAW:10" )
        local b n
        for b in "${bitname[@]}"; do
            n=${b##*:}
            if (( ! (gpuarg >> n & 1) )); then
                echo "!! op2_gpu=$gpuarg is missing ${b%%:*} (bit $n)."
                bad=1
            fi
        done
        if (( gpuarg & (1<<12) )); then
            echo "!! op2_gpu=$gpuarg sets SYSMEM -- that kills the boot at ~4.5 s"
            echo "   (b508 and b509 both did) and there would be no panel to read."
            bad=1
        fi
    fi

    # THIS ROUND'S DELIVERABLES, all KERNEL strings. The plugin's lines live in
    # out/ios12-root.hfs and are checked in the rootfs section below -- putting
    # a plugin string in this list is how a preflight reports MISSING for a
    # string that is in the other binary.
    for t in "F4b-2a name" \
             "F4b-2a fs \"%s\" prog %d where %u" \
             "MATCH-WITHOUT-A-WRITE" \
             "FS re-bind (arm %u) objoff 0x%08x" \
             "b520 arm %u declares hlsq %u ctrl %u" \
             "ca_uber_fragment_lp0_cp0_fo1" \
             "ca_uber_fragment_lp0_cp0_fo2"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b520 string \"$t\" -- the kernel build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done

    # The display path must still be the one b513 showed, or the panel
    # comparison has no referent.
    for t in "b512 CTL_FLUSH=0x%08x (all blocks" \
             "msm8916 scanout ON %ux%u stride=%u" \
             "copy %ux%u -> %ux%u stride %u dst_nz=%u/%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the display string \"$t\"."
            bad=1
        fi
    done
    return $bad
}

echo "=== b520: F4b-2a -- what a bind declares ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, F4b-2a + display strings present"

# The system image must be a clean file on disk, not a mounted volume whose
# writes may still be in flight -- fastboot reads the raw bytes.
if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# A PLUGIN CHANGE ALWAYS NEEDS THE ROOTFS FLASHED. This round edits OP2Metal.m,
# so SKIP_ROOTFS is NOT legitimate here and defaults to 0. (It is only ever
# legitimate after a FULL flash completed, because an aborted sparse flash
# corrupts the partition and "bundle unchanged" does not imply "partition
# intact".)
SKIP_ROOTFS="${SKIP_ROOTFS:-0}"
if [[ "$SKIP_ROOTFS" == "1" ]]; then
    echo "!! SKIP_ROOTFS=1 is NOT valid for b520: op2metal changed this round."
    echo "   The bundle on the device would be b513's, with no F4b-2a code in it,"
    echo "   and this boot would measure nothing while looking like a failure."
    exit 2
fi
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo9" "ca_uber_fragment_lp0_cp0_fo2"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b520 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: b520 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b520-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b520, live capture ${LIVE_SECS}s ==="
if ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
fi
FLASHED=1
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi

echo "    --- F4b-2a, the kernel side (name -> program -> verdict) ---"
grep -a 'OP2 KMD: F4b-2a' "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -12

echo "    --- F4b-2a, the plugin side (what the plugin asked for) ---"
grep -a 'OP2 METAL: F4b-2a' "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -12

echo "    --- the draws and fills that carried it ---"
grep -a 'OP2 KMD: draw id \|OP2 KMD: fill id \|OP2 KMD: draw tail' \
    "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -24

echo "    --- the display path, unchanged and still the referent ---"
grep -a 'b512 CTL_FLUSH\|msm8916 scanout ON\|OP2 FB: copy \|now showing' \
    "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -12

echo "    --- everything else ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -20

echo "    --- verdict ---"
# Fourteen arms plus a guard, twice per boot. Arms 0-9 are the baseline,
# arm 6 is the constant path's liveness check, arms 10-13 are this boot.
printf '      arm lines:            %s   (expect 30: arms 0-13, twice)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
for a in 10 11 12 13; do
    printf '      ... arm %s MATCH:      %s   (expect 2: 0x80808080)\n' "$a" \
        "$(grep -ac "OP2 METAL: F4b-2a: arm ${a} .* MATCH\$" "/tmp/${TAG}-live.log" 2>/dev/null || true)"
done
printf '      ... arm 6 CHANGED:    %s   (expect 2: the constant path is live)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm 6 .* CHANGED$' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... any MISMATCH:     %s   (expect 18: arms 0-5, 7, 8, 9, twice)\n' \
    "$(grep -ac 'MISMATCH' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard REFUSED:        %s   (expect 2: one per process)\n' \
    "$(grep -ac 'REFUSED BY NAME (correct)' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard ACCEPTED wrong: %s   (must be 0)\n' \
    "$(grep -ac 'ACCEPTED (WRONG' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... MATCH-WITHOUT:    %s   (must be 0)\n' \
    "$(grep -ac 'MATCH-WITHOUT-A-WRITE' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      panic lines:          %s\n' \
    "$(grep -ac 'panic\|Panic' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
printf '      declaration lines:    %s   (expect >=8: arms 10-13, 2 draws, 2 procs)\n' \
    "$(grep -ac 'b520 arm .* declares hlsq' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      re-binds emitted:     %s   (expect >=18: arm 13 plus arms 5/7/8/9)\n' \
    "$(grep -ac 'FS re-bind (arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
echo "      the last declaration the driver emitted (RENDERED text -- the"
echo "      preflight greps the BINARY's format string, a verdict greps the LOG):"
grep -a 'b520 arm .* declares hlsq' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | tail -1 | sed 's/^/        /'
echo
echo "      ARMS 10-13 ARE THE QUESTIONS:"
grep -a 'OP2 METAL: F4b-2a: arm 1[0-3] ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | sed 's/^/        /' | head -8
echo
echo "      and arm 6, which must still be the constant's answer:"
grep -a 'OP2 METAL: F4b-2a: arm 6 ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | sed 's/^/        /' | head -2
echo
echo "      the ten baselines:"
grep -a 'OP2 METAL: F4b-2a: arm [0-9] ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | head -10 | sed 's/^/        /'
echo
echo "      the kernel's own view of the last arms (carries fsWhere and the name):"
grep -a 'OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | tail -4 | sed 's/^/        /'
echo
echo "    THE QUESTION FOR THE PANEL:"
echo "      a MID-GREY square with arm 10, 11 or 12 MATCH"
echo "        -> that declaration group is what makes the SP reload the program."
echo "           F4b-2a closes on it and the next boot is per-name selection."
echo "      a MID-GREY square only on arm 13"
echo "        -> the declarations are not it; the bind carries something else."
echo "           PVT memory is NOT the candidate -- the ring already emits"
echo "           SP_FS_PVT_MEM on every draw -- so the order is what is left."
echo "      all four white, arm 6 still 0x0000ffff"
echo "        -> NOT a refutation of the declarations, and do not read it as"
echo "           one. These arms re-declare the stage in the order the init"
echo "           bind uses, and that order writes OBJ_START before"
echo "           SP_FS_LENGTH_REG and HLSQ_FS_CONTROL (docs/11 7.23). A latch"
echo "           that commits before its data looks exactly like a no-op."
echo "           b521 is the same bind in fd3's order, one variable; b522 puts"
echo "           the bind in its own fenced submission before the draw."
echo
echo "    (screen: flash b520, bands OFF, LIVE ${LIVE_SECS}s)"
