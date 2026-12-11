#!/bin/bash
#
# b516: WHERE DOES THE FRAGMENT SHADER READ ITS PROGRAM AT ALL?
#
# WHAT b515 SETTLED
#
#   Three arms put 0.5 in ONE copy of the fragment program and 1.0 in the other
#   -- the page at 984, the block-6 CP_LOAD_STATE upload, and both -- each with
#   a 0xa5a5a5a5 sentinel in the measured window. Every arm read 0xffffffff:
#
#     arm 0  page@984=0.5 upload=1.0   first 0xffffffff changed 256/4096
#     arm 1  upload=0.5   page@984=1.0 first 0xffffffff changed 256/4096
#     arm 2  both=0.5                  first 0xffffffff changed 256/4096
#     control, every submission        changed 4096/4096 first 0xffffffff
#
#   Arm 2 is the answer: with 0.5 in BOTH copies a full-surface draw still wrote
#   1.0. So the FS executes NEITHER copy, and the question is no longer "which
#   copy" but "where does it read from at all".
#
#   The tell was already in the file. drawPrepare() copies the program to
#   offsets 0 and 984 "because both stages run the same program" -- so the FS
#   has never run a program different from the VS.
#
# WHAT b516 ADDS -- two arms, and each has a different failure story
#
#   arm 3  THE FS GETS ITS OWN PAGE: program at OFFSET 0 of a second page,
#          SP_FS_OBJ_OFFSET 0, SP_FS_OBJ_START = that page.
#            grey  -> the FS reads OBJ_START + OBJ_OFFSET, and the hand-decoded
#                     SHADEROBJOFFSET field (bit 25 of the third dword written
#                     to SP_FS_CTRL_REG0) was the defect. This is the likely
#                     real fix, and it is what fd3 does.
#            white -> the FS reads the shared page regardless of OBJ_START, so
#                     the next question is the instruction-buffer mode.
#
#   arm 4  THE SELECTED PROGRAM AT OFFSET 0 of the shared page, i.e. in the VS's
#          own slot.
#            grey           -> the FS reads offset 0, which is exactly what the
#                              "both stages run the same program" comment
#                              implies, and every program change since b343 was
#                              made to a copy nobody reads.
#            nothing drawn  -> offset 0 is the VS's, and overwriting it broke
#                              the geometry. Also a useful answer: it says the
#                              VS reads offset 0.
#
#   Arms 0, 1, 2 are kept as controls, so the boot still contains its own
#   baseline. The guard (unknown name fo9 -> REFUSED by name) is kept too; b515
#   confirmed that instrument works (kr 0x0, status 0xe00002f0).
#
# WHAT THE INSTRUMENTS ARE, AFTER TWO REPAIRS
#
#   a. The kernel prefills the measured window (first box*box dwords, LINEAR --
#      exactly drawInto's `region`) with 0xa5a5a5a5 before each SHADED draw, so
#      `changed` counts dwords THAT submission wrote. b514's `changed 0` was an
#      inherited value; b515's `changed 256` is a write.
#   b. MATCH requires changed > 0 as well as the value. The case that fooled
#      b514 has its own label, MATCH-WITHOUT-A-WRITE.
#
# THE CMDLINE IS b513/b514/b515's, BYTE FOR BYTE (247 B)
#
#   cpus=2 present and load-bearing, metal=2 present, op2fb_bands absent.
#
# WHAT FAILURE LOOKS LIKE
#
#   arm 3 MATCH            -> F4b-2a closes: a separate FS page at offset 0.
#   arm 4 MATCH            -> the FS reads offset 0; the fix is a page per stage
#                             with the VS at 0 and the FS at its own base.
#   both MISMATCH          -> neither address is it. Next suspects: the
#                             instruction-buffer mode (BUFFER vs CACHE) and
#                             SP_FS_LENGTH. Read `changed` for each arm: 256
#                             means the draw ran and wrote 1.0, 0 means it wrote
#                             nothing.
#   all arms changed 0     -> the draw itself stopped writing; compare against
#                             b515's `changed 256` for the same submission.
#   boot loop at ~6 s      -> cpus=2 went missing. Preflight blocks it.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b516}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b516-b1.img"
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
SHOW='OP2 METAL: F4b-2a\|OP2 KMD: F4b-2a\|OP2 METAL: F4b-2a: arm \|OP2 FB: b512\|OP2 FB: msm8916\|OP2 FB: copy \|OP2 FB TL\|OP2 FB GEO\|OP2 FB SRC\|OP2 FB: now showing\|OP2 KMD: draw \|OP2 KMD: fill \|DISPLAY HAND-OFF\|booted to homescreen\|panic\|Panic\|assertion failed\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b516-preflight.strings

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
             "ca_uber_fragment_lp0_cp0_fo1"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b516 string \"$t\" -- the kernel build"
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

echo "=== b516: F4b-2a -- where does the FS read its program? ==="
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
    echo "!! SKIP_ROOTFS=1 is NOT valid for b516: op2metal changed this round."
    echo "   The bundle on the device would be b513's, with no F4b-2a code in it,"
    echo "   and this boot would measure nothing while looking like a failure."
    exit 2
fi
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo9"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b516 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: b516 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b516-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b516, live capture ${LIVE_SECS}s ==="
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
# Five location arms (all expecting 0x80808080) plus one guard. Every count is
# printed against its denominator: a count without one has been misread both
# ways in this project.
printf '      arm lines:            %s   (expect 5: arms 0-4)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... arm MATCH:        %s   (of 5; 0 means no location is right)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm .* MATCH' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard REFUSED:        %s   (expect 1)\n' \
    "$(grep -ac 'REFUSED BY NAME (correct)' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard ACCEPTED wrong: %s   (must be 0)\n' \
    "$(grep -ac 'ACCEPTED (WRONG' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      kernel verdicts:      %s\n' \
    "$(grep -ac 'OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... MATCH-WITHOUT:    %s   (must be 0)\n' \
    "$(grep -ac 'MATCH-WITHOUT-A-WRITE' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      panic lines:          %s\n' \
    "$(grep -ac 'panic\|Panic' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
echo "      THE FIVE ARMS, in order. changed 256 = the draw wrote this submission;"
echo "      first 0x80808080 = THAT address is the one the FS reads."
grep -a 'OP2 METAL: F4b-2a: arm ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | head -5 | sed 's/^/        /'
echo
echo "      and the kernel's own view, which also carries fsWhere:"
grep -a 'OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | head -5 | sed 's/^/        /'
echo
echo "    THE QUESTION FOR THE PANEL:"
echo "      a MID-GREY square at top left (dimmer than b513's white one)"
echo "        -> one of arms 3/4 is the address the FS reads; the log says which."
echo "      the square still WHITE"
echo "        -> neither OBJ_START nor offset 0 is it. The next suspect is the"
echo "           instruction-buffer mode, not another address."
echo "      no square at all"
echo "        -> if arm 4 was the one that did it, offset 0 is the VS's slot and"
echo "           overwriting it broke the geometry (an answer, not a failure)."
echo
echo "    (screen: flash b516, bands OFF, LIVE ${LIVE_SECS}s)"
