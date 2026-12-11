#!/bin/bash
#
# b519: THE SAME LOAD, BY ADDRESS -- is STATE_SRC the whole difference?
#
# WHAT b518 SETTLED, in one dword
#
#   Arm 6 moved ONLY the fragment constant block to page+128 and the box went
#   from 0xffffffff to 0x0000ffff -- which is kIr3FsProbe's own arithmetic:
#
#       mov.f32f32 r0.x, 1.0
#       mov.f32f32 r0.y, 1.0
#       mov.f32f32 r0.z, c0.z      <- kFsConst 1.0 -> 0xffffffff
#       mov.f32f32 r0.w, c1.x      <- kFsConstZero 0.0 -> 0x0000ffff
#       end
#
#   So the fragment stage EXECUTES, it READS the constant file, and the program
#   running is kIr3FsProbe. That program exists at exactly one address in this
#   driver: offset 0 of fShaderFsVirt, the FS's OWN page, written at line 4898
#   and nowhere else. Offset 984 of the shared page -- where every arm of
#   b514-b517 wrote -- is read by NOTHING. drawPrepare()'s own note has said so
#   since b400: "the FS is deliberately NOT switched: it keeps kIr3FsProbe on
#   its own page".
#
#   And arm 6's constant block was loaded by CP_LOAD_STATE from inside the
#   DRAWING submission, so that packet does reach the SP.
#
# WHAT b518 ARM 7 FAILED TO DO, AND WHY THAT IS NARROW
#
#   Arm 7 = arm 5 + CP_LOAD_STATE type SHADER, and it was emitted (the log shows
#   it, twice, control draw and surface draw), retired 4/4, and changed nothing.
#
#   The difference between arm 6's load and arm 7's is not the packet. It is
#   STATE_SRC:
#
#       the constant load   SS_INDIRECT   works   (arm 6, b419, b420)
#       the shader load     SS_DIRECT     inert   (arm 7, and b408)
#
#   b420 established that split for constants, which is why the constant load in
#   sysmem_stream_d has been indirect since b420. The shader load has only ever
#   been tried DIRECT -- including in b408, the boot whose conclusion "the
#   payload is not the program" has been quoted ever since. b408 did not test the
#   shader load. It tested the inert form of it.
#
# ARMS 8 AND 9 -- ONE PACKET DIFFERS FROM ARM 7
#
#     CP_LOAD_STATE block FS, type SHADER, dst 0, numUnit 5, src = the page
#     address (SS_INDIRECT), instead of the ten payload dwords in the ring.
#
#   Same bytes, same page, same address registers. The page is arm 3/5/7's,
#   which drawPrepare() fills with the SELECTED program, so the name still
#   decides what is on it.
#
#   Arms 8 and 9 differ only in the NAME, and that is the per-name claim itself:
#
#     arm 8  fo1  0.5   -> page holds kIr3MovHalf     expect 0x80808080
#     arm 9  fo2  0.25  -> page holds kIr3MovQuarter  expect 0x40404040
#
#   fo2 is a NEW entry in the name table, added for this boot, and 0.25 is not a
#   cosmetic choice: the program already running produces 0xffffffff, so a
#   control that expected 0xffffffff could pass with nothing having happened.
#   0x40404040 cannot be inherited from any earlier submission in this boot.
#   0.25 is 0x3e800000 and RGBA8 of it is 0x40 in every channel, so the dword is
#   the same under every channel order -- the property 1.0 and 0.5 already have.
#
# THE TEN ARMS, in order
#
#   0  page@984=0.5  upload=1.0        baseline, known white
#   1  upload=0.5    page@984=1.0      b515's arm
#   2  both=0.5                        b515's control
#   3  own page, no bind               b516's arm 3
#   4  shared page offset 0            b516's arm 4
#   5  own page + the two registers    b517's arm 5, known white
#   6  CONST@128                       b518's question, known 0x0000ffff
#   7  arm 5 + FS shader load DIRECT   b518's arm 7, known white
#   8  ARM 7 WITH SS_INDIRECT          <-- this boot's first question
#   9  ARM 8 WITH NAME fo2 (0.25)      <-- this boot's second question
#
#   Arms 0-7 are kept so the boot carries its own baseline. Arm 6 in particular
#   must still read 0x0000ffff: it is the only arm that proves the constant path
#   is still live in THIS image, and without it a white arm 8 could be a broken
#   constant load rather than a latched program.
#
# WHAT FAILURE LOOKS LIKE
#
#   arm 8 0x80808080 and arm 9 0x40404040  -> the indirect load delivers the
#       program, the name decides which program, and F4b-2a CLOSES.
#   arm 8 grey but arm 9 white            -> the load works and the NAME does
#       not: gOP2FsProg is not reaching drawPrepare, or the page is not
#       refilled. Then the fault is the table, not the pipe.
#   arm 8 white, arm 6 still 0x0000ffff   -> the transport is not the difference
#       either. The program is loaded by something that is neither the address
#       registers nor a CP_LOAD_STATE, and the next surface is the state
#       memory / HLSQ path itself.
#   arm 6 no longer 0x0000ffff            -> this image is not comparable with
#       b518 and NOTHING in the boot means what it says.
#   any arm under 4/4                      -> the load wedged the pipe; the
#       arms before it are still readable, which is why the risky ones are last.
#
# THE CMDLINE IS b513..b518's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b519}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b519-b1.img"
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
SHOW='FS shader load INDIRECT\|FS re-bind (arm \|OP2 METAL: F4b-2a\|OP2 KMD: F4b-2a\|OP2 METAL: F4b-2a: arm \|OP2 FB: b512\|OP2 FB: msm8916\|OP2 FB: copy \|OP2 FB TL\|OP2 FB GEO\|OP2 FB SRC\|OP2 FB: now showing\|OP2 KMD: draw \|OP2 KMD: fill \|DISPLAY HAND-OFF\|booted to homescreen\|panic\|Panic\|assertion failed\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b519-preflight.strings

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
             "b519 arm %u FS shader load INDIRECT %u inst" \
             "ca_uber_fragment_lp0_cp0_fo1" \
             "ca_uber_fragment_lp0_cp0_fo2"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b519 string \"$t\" -- the kernel build"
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

echo "=== b519: F4b-2a -- the same load, by address ==="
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
    echo "!! SKIP_ROOTFS=1 is NOT valid for b519: op2metal changed this round."
    echo "   The bundle on the device would be b513's, with no F4b-2a code in it,"
    echo "   and this boot would measure nothing while looking like a failure."
    exit 2
fi
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo9" "ca_uber_fragment_lp0_cp0_fo2"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b519 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: b519 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b519-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b519, live capture ${LIVE_SECS}s ==="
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
# Ten location arms plus one guard. Arms 0-7 are the baseline, arm 6 is the
# constant path's liveness check, arms 8 and 9 are this boot's questions.
#
# EVERY ARM COUNT IS DOUBLED. The plugin's -commit runs once per PROCESS that
# loads it and two do (SpringBoard and backboardd), so the arm set runs twice
# per boot: b518 measured 16 arm lines for 8 arms, with both runs agreeing on
# every arm. That is why the expectations below are 2x, and it is also why one
# boot is an internal replication rather than a single sample.
#
# The packet counts are '>=' because a submission emits one per DRAW and each
# KMD call makes two (control + surface), and because real compositor frames
# after the arms inherit the last arm's value and emit the same packets again.
printf '      arm lines:            %s   (expect 20: arms 0-9, twice)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... arm 8 MATCH:      %s   (expect 2: 0x80808080)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm 8 .* MATCH$' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... arm 9 MATCH:      %s   (expect 2: 0x40404040)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm 9 .* MATCH$' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... arm 6 CHANGED:    %s   (expect 2: the constant path is live)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm 6 .* CHANGED$' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... any MISMATCH:     %s   (expect 16: arms 0-5 and 7, twice)\n' \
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
printf '      indirect loads:       %s   (expect >=8: arms 8 and 9, 2 draws, 2 procs)\n' \
    "$(grep -ac 'FS shader load INDIRECT' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      re-binds emitted:     %s   (expect >=16: arms 5/7/8/9, 2 draws, 2 procs)\n' \
    "$(grep -ac 'FS re-bind (arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
echo "      the last indirect load the driver emitted (RENDERED, no %u -- the"
echo "      preflight greps the BINARY's format string, a verdict greps the LOG):"
grep -a 'FS shader load INDIRECT' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | tail -1 | sed 's/^/        /'
echo
echo "      ARM 8 AND ARM 9 ARE THE QUESTIONS:"
grep -a 'OP2 METAL: F4b-2a: arm [89] ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | sed 's/^/        /' | head -4
echo
echo "      and arm 6, which must still be the constant's answer:"
grep -a 'OP2 METAL: F4b-2a: arm 6 ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | sed 's/^/        /' | head -2
echo
echo "      the eight baselines:"
grep -a 'OP2 METAL: F4b-2a: arm [0-5] \|OP2 METAL: F4b-2a: arm 7 ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | head -8 | sed 's/^/        /'
echo
echo "      the kernel's own view of the last arms (carries fsWhere and the name):"
grep -a 'OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | tail -3 | sed 's/^/        /'
echo
echo "    THE QUESTION FOR THE PANEL:"
echo "      a MID-GREY square (0.5) and arm 8 MATCH"
echo "        -> F4b-2a closes: the name selects the program, delivered by an"
echo "           indirect CP_LOAD_STATE. Arm 9's darker square (0.25) confirms it."
echo "      a square at 0.25 grey and arm 9 MATCH but arm 8 white"
echo "        -> the transport works and the name table does not. Fault is ours."
echo "      white, with arm 6 still 0x0000ffff"
echo "        -> the transport is not the difference either; the program is loaded"
echo "           by neither the address registers nor a CP_LOAD_STATE."
echo
echo "    (screen: flash b519, bands OFF, LIVE ${LIVE_SECS}s)"
