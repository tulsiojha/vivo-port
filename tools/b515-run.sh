#!/bin/bash
#
# b515: WHICH COPY OF THE FRAGMENT PROGRAM DOES THE SP EXECUTE?
#
# WHAT b515 FOUND (and why it did not close)
#
#   b515 wired the name->program mapping and the refusal worked 35 times, but no
#   pixel proved the program ran. Its two read-backs were:
#
#     fo0  first 0xffffffff  MATCH      changed 0/4096
#     fo1  first 0xffffffff  MISMATCH   changed 0/4096
#
#   The F4b-1 quad BEFORE them had already written 0xffffffff into that box, so
#   fo0's MATCH was inherited and fo0 wrote nothing. The verdict tested `first`
#   alone -- a test satisfiable without the thing it tests.
#
#   The decisive line was the CONTROL, in the fo1 submission, with 0.5 at page
#   offset 984 (fd3's fsoff, SP_FS_OBJ_OFFSET = 123 * 8):
#
#     control fences 4/4 changed 4096/4096 first 0xffffffff
#
#   A 4096/4096 write producing 1.0 while the page holds 0.5:
#
#     THE SP DOES NOT EXECUTE THE BYTES AT PAGE OFFSET 984.
#
#   The driver has written the fragment program TWICE since b343 -- the page copy
#   in drawPrepare() and a block-6 CP_LOAD_STATE upload in the stream builder --
#   and the two have always held the same bytes, so no boot could tell them apart.
#
# WHAT b515 ASKS
#
#   Not "does the name select the program" (that is wired) but WHERE the selected
#   program has to be. Three arms, same name (fo1, the 0.5 program), one copy
#   carrying 0.5 and the other 1.0:
#
#     arm 0  page@984=0.5  upload=1.0   -> 0x80808080 means the PAGE runs
#     arm 1  upload=0.5    page@984=1.0 -> 0x80808080 means the UPLOAD runs
#     arm 2  both=0.5                   -> the CONTROL
#
#   Arm 2 is what makes a null result readable. If it also reads 0xffffffff then
#   0.5 never reaches the output at all and the location was never the question.
#   Without it, arms 0 and 1 both failing is ambiguous between "wrong copy" and
#   "0.5 does not survive this pipe" -- the shape of b504's withdrawn drain=0.
#
#   A fourth submission keeps the b515 guard: an unknown name (fo9) must be
#   REFUSED by name. b515 reported that refusal as "ACCEPTED (WRONG)" because the
#   kernel returned an error and IOKit then did not deliver the structure output;
#   the kernel now returns success for a deliberate refusal and puts the reason in
#   out.status, so this line can be believed.
#
# THE TWO INSTRUMENT CHANGES
#
#   a. The kernel prefills the measured window (the first box*box dwords, read
#      LINEARLY -- exactly drawInto's `region`) with 0xa5a5a5a5 before each SHADED
#      draw, so `changed` counts dwords THAT submission wrote and cannot be
#      inherited.
#   b. MATCH now requires changed > 0 as well as the value, and the case that
#      fooled b515 has its own label: MATCH-WITHOUT-A-WRITE.
#
# THE CMDLINE IS b513/b515's, BYTE FOR BYTE (247 B)
#
#   cpus=2 present and load-bearing, metal=2 present, op2fb_bands absent.
#   One variable against b515: where the program is, and the two instruments.
#
# WHAT FAILURE LOOKS LIKE
#
#   arm 2 MATCH, arms 0 and 1 MISMATCH  -> neither copy is executed as placed;
#                                          the program must be reaching the SP
#                                          some third way (a cached fetch at a
#                                          fixed address is the next suspect).
#   arms 0 and 2 MATCH, arm 1 MISMATCH  -> the page is the carrier, as designed;
#                                          b515 failed only because the box was
#                                          already white. F4b-2a closes.
#   arm 1 MATCH only                    -> the upload is the carrier; the page
#                                          copy at 984 has been dead since b343.
#   all three MISMATCH                  -> 0.5 never reaches the output: the FS
#                                          is not running our program at all, and
#                                          the question moves to SP_FS_LENGTH /
#                                          the instruction buffer mode.
#   boot loop at ~6 s                   -> cpus=2 went missing. Preflight blocks it.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b515}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b515-b1.img"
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
    local img="$1" bad=0 dump=/tmp/b515-preflight.strings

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
            echo "!! $img is missing the b515 string \"$t\" -- the kernel build"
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

echo "=== b515: F4b-2a -- the fragment name selects the program ==="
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
    echo "!! SKIP_ROOTFS=1 is NOT valid for b515: op2metal changed this round."
    echo "   The bundle on the device would be b513's, with no F4b-2a code in it,"
    echo "   and this boot would measure nothing while looking like a failure."
    exit 2
fi
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo9"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b515 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: b515 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b515-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b515, live capture ${LIVE_SECS}s ==="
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
# Every number here is one the text asserts, and each has its denominator: three
# location arms (all expecting 0x80808080) plus one guard.
printf '      arm lines:            %s   (expect 3: arms 0,1,2)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... arm MATCH:        %s   (each arm 2/2 here, 3 arms)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm .* MATCH' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard REFUSED:        %s   (expect 1)\n' \
    "$(grep -ac 'REFUSED BY NAME (correct)' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard ACCEPTED wrong: %s   (must be 0)\n' \
    "$(grep -ac 'ACCEPTED (WRONG' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      kernel verdicts:      %s\n' \
    "$(grep -ac 'OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... MATCH-WITHOUT:    %s   (the b514 failure; must be 0)\n' \
    "$(grep -ac 'MATCH-WITHOUT-A-WRITE' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin loaded:        %s\n' \
    "$(grep -ac 'OP2 METAL: plugin loaded' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      panic lines:          %s\n' \
    "$(grep -ac 'panic\|Panic' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
echo "      THE THREE ARMS (the whole rung). Reading: a line with changed>0 and"
echo "      first 0x80808080 means THAT copy is the one the SP executes."
grep -a 'OP2 METAL: F4b-2a: arm \|OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | head -8 | sed 's/^/        /'
echo
echo "    THE QUESTION FOR THE PANEL:"
echo "      a MID-GREY square at top left (dimmer than b513's white one)"
echo "        -> arm 2 wrote 0.5 through to the panel; the log then says WHICH"
echo "           copy carries it. F4b-2a closes on the arm that matched."
echo "      the square still WHITE"
echo "        -> no arm reached the output; read which arms said changed 0 and"
echo "           which said changed 256: that separates 'wrong copy' from"
echo "           'program not run at all'."
echo "      no square at all"
echo "        -> compare 'copy ... dst_nz=' and 'now showing' above."
echo
echo "    (screen: flash b515, bands OFF, LIVE ${LIVE_SECS}s)"
