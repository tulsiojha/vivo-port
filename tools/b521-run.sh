#!/bin/bash
#
# b521: THE SAME BIND, IN fd3's ORDER -- IS THE SEQUENCE WHAT WEDGES IT?
#
# WHAT b520 MEASURED (docs/11 7.27)
#
#   The declarations are NOT the trigger. Arms 10 (HLSQ_VS/FS_CONTROL), 11
#   (SP_FS_CTRL_REG0/1) and 12 (both) each read 0xffffffff -- exactly the
#   arm-9 baseline -- with the pipe retiring every fence (4/4). Declaring a
#   stage does not make the SP re-read its program.
#
#   And the bind AS THIS DRIVER ISSUES IT wedges the CP: arm 13 read
#   fences 0/4, and all 39 draws after it read 0/0 to the end of the boot.
#   b344 reproduced.
#
#   So the wedge lives in the one thing b520 held constant: the ORDER.
#
# WHAT THIS BOOT CHANGES -- ONE THING
#
#   Arm 13 calls op2_c3_shader_bind_fd3() instead of op2_c3_shader_bind().
#   Same values, fd3's sequence, taken from fd3_program.c (25.0.7):
#
#     HLSQ_CONTROL_0..3
#     HLSQ_VS_CONTROL, HLSQ_FS_CONTROL
#     SP_VS_LENGTH_REG
#     SP_VS_CTRL_REG0, 1, PARAM
#     SP_FS_LENGTH_REG
#     SP_FS_CTRL_REG0, 1          two dwords, NOT three
#     SP_VS_OBJ_OFFSET_REG, 2     offset then OBJ_START -- the latch, last
#     SP_FS_OBJ_OFFSET_REG, 2     offset then OBJ_START -- the latch, last
#
#   This driver issues: CTRL_REG0(+OBJ_OFFSET) -> OBJ_START -> LENGTH -> HLSQ.
#   The latch is written before the length it commits, and the stage control
#   arrives after everything.
#
#   NOTHING ELSE MOVES. Arms 0-12, the plugin bundle, the rootfs and the
#   cmdline are b520's. op2_c3_shader_bind() is untouched, so the init stream
#   is unchanged and the baseline stays comparable.
#
# KERNEL-ONLY, SO NO SYSTEM FLASH
#
#   The plugin is unchanged, so the 14-arm bundle already on the device is the
#   right one. SKIP_ROOTFS defaults to 1 -- legitimate only because b520's own
#   full system flash completed (40 OKAY, 183.6 s). The bundle is still
#   verified by string below, so a stale rootfs cannot pass silently.
#
# WHAT EACH ANSWER MEANS
#
#   arm 13 MATCH (0x80808080) and the pipe alive afterwards
#       -> the order WAS the bug. F4b-2a closes on it: a correct bind works
#          inside a drawing submission, and per-name selection is next.
#   arm 13 white but fences 4/4
#       -> the bind no longer deadlocks but still does not reload. The order
#          fixed the hang and not the load; next is CACHE + CACHEINVALID.
#   arm 13 fences 0/4 again
#       -> the order is not the cause of the wedge. The bind itself is fatal
#          in a draw on this part, and the program must be selected at init.
#   arm 6 not 0x0000ffff
#       -> this image is not comparable with b520 and nothing else in the
#          boot means what it says.
#
# HOW TO READ A BOOT THAT WEDGES
#
#   The sweep runs 10x per boot (5 per process, two processes). If arm 13
#   wedges, ONLY THE FIRST PASS IS VALID and every later pass reads 0/0 from
#   its arm 0 -- that is silence, not agreement. Read a pass by its POSITION
#   in the log, never from the total.
#
# THE CMDLINE IS b520's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b521}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b521-b1.img"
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
SHOW='b521 arm \|FS shader load INDIRECT\|FS re-bind (arm \|OP2 METAL: F4b-2a\|OP2 KMD: F4b-2a\|OP2 METAL: F4b-2a: arm \|OP2 FB: b512\|OP2 FB: msm8916\|OP2 FB: copy \|OP2 FB TL\|OP2 FB GEO\|OP2 FB SRC\|OP2 FB: now showing\|OP2 KMD: draw \|OP2 KMD: fill \|DISPLAY HAND-OFF\|booted to homescreen\|panic\|Panic\|assertion failed\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b521-preflight.strings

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
             "b521 arm %u declares hlsq %u ctrl %u bind %s" \
             "ca_uber_fragment_lp0_cp0_fo1" \
             "ca_uber_fragment_lp0_cp0_fo2"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b521 string \"$t\" -- the kernel build"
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

echo "=== b521: F4b-2a -- the same bind, in fd3's order ==="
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

# b521 DOES NOT CHANGE THE PLUGIN -- it changes the kernel's bind order only --
# so the 14-arm bundle already on the device is the right one and SKIP_ROOTFS
# defaults to 1. That is legitimate ONLY because b520's own full system flash
# completed (40 OKAY, 183.6 s): an aborted sparse flash corrupts the partition,
# and "bundle unchanged" does not imply "partition intact". The bundle is still
# verified by string below, so a stale rootfs cannot pass silently.
SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo9" "ca_uber_fragment_lp0_cp0_fo2"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b520 bundle (unchanged by b521) (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: bundle present (b521 does not change it) -- system flash will be SKIPPED"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "$SKIP_ROOTFS" == "1" ]]; then
    echo "=== system partition: SKIPPED (kernel-only round; bundle verified above) ==="
else
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b521-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b521, live capture ${LIVE_SECS}s ==="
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
    "$(grep -ac 'b521 arm .* declares hlsq' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      re-binds emitted:     %s   (expect >=18: arm 13 plus arms 5/7/8/9)\n' \
    "$(grep -ac 'FS re-bind (arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
echo "      the last declaration the driver emitted (RENDERED text -- the"
echo "      preflight greps the BINARY's format string, a verdict greps the LOG):"
grep -a 'b521 arm .* declares hlsq' "/tmp/${TAG}-live.log" 2>/dev/null \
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
echo "    THE QUESTION, AND IT IS ONE: does the ORDER stop the wedge?"
echo
echo "      arm 13 MATCH (0x80808080) and arm 6 still 0x0000ffff"
echo "        -> the order WAS the bug. A bind works inside a drawing"
echo "           submission, F4b-2a closes on it, and the next boot is the"
echo "           per-name selection F4b-2a actually asks for."
echo "      arm 13 white BUT fences 4/4 (no wedge)"
echo "        -> the order fixed the deadlock and not the load. That is still"
echo "           progress: the bind is now usable, and b523 is CACHE +"
echo "           CACHEINVALID with a DIFFERENT program at the pointer."
echo "      arm 13 fences 0/4 AGAIN"
echo "        -> the order is not what wedges it. A bind is fatal in a draw on"
echo "           this part whatever its sequence, and the program has to be"
echo "           selected at INIT, before the page is written -- which is what"
echo "           F4b-2a literally asks for (per-name, not per-draw)."
echo
echo "      READ THE PASS, NOT THE TOTAL. The sweep runs 10x per boot (5 per"
echo "      process, two processes). If arm 13 wedges, only pass 1 is valid:"
echo "      every later pass reads 0/0 from its arm 0, which is silence and"
echo "      not agreement. Find pass 1 by position (first 14 arm lines)."
echo
echo "    (screen: flash b521, bands OFF, LIVE ${LIVE_SECS}s)"
