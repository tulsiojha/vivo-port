#!/bin/bash
#
# b517: THE TWO-REGISTER RE-BIND -- the only way left to choose a program per draw
#
# WHAT THREE BOOTS SETTLED
#
#   b514  0.5 at page offset 984            -> white (control wrote 4096/4096)
#   b515  0.5 in the page, the upload, and both -> white, all three
#   b516  a separate FS page, and offset 0  -> white, and arm 4 left the
#                                              GEOMETRY unchanged too
#
#   The reason is one #define: A306_D4_BIND_IN_DRAW is 0, so the drawing
#   submission emits NO SP register and NO CP_LOAD_STATE upload. The SP runs on
#   the state stage 2b gave it at INIT -- and b436 measured this GPU's fetches to
#   be cached per address, so rewriting the page at the same address returns the
#   OLD bytes. Every arm so far rewrote an address the SP had already cached.
#
#   Changing the address needs a bind. The full bind is off because it wedges:
#   docs/08 records b344 running BIND_IN_DRAW=1 and getting `fences 2/4`, "a bind
#   inside the drawing submission blocks before the draw". But b344 never said
#   WHICH of the bind's writes does, and the bind writes a great deal -- HLSQ
#   control with the restart bits, PVT memory, both lengths, both OBJ_STARTs and
#   two shader uploads.
#
# WHAT b517 EMITS -- two registers, nothing else
#
#     SP_FS_OBJ_OFFSET = (128 << 16) | 0     constant object offset preserved,
#                                            shader object offset 0
#     SP_FS_OBJ_START  = the FS's own page   an address never fetched from
#
#   The fresh page is the point: the per-address fetch cache cannot answer for an
#   address the SP has never read. OBJ_OFFSET keeps 128 in the constant field
#   because zeroing it would break the constants and the colour would fail for a
#   reason that has nothing to do with the program.
#
# TWO QUESTIONS, ONE BOOT
#
#   a. does the submission still retire 4/4?  (b344's wedge, narrowed)
#   b. does the box turn grey?               (is a fresh address enough)
#
# THE SIX ARMS, in order, all with the same name (fo1, the 0.5 program)
#
#   0  page@984=0.5  upload=1.0        baseline, known white
#   1  upload=0.5    page@984=1.0      b515's arm (the upload is not emitted either)
#   2  both=0.5                        b515's control
#   3  own page, no bind               b516's arm 3, known white
#   4  shared page offset 0            b516's arm 4, known white + geometry intact
#   5  OWN PAGE + THE TWO REGISTERS    <-- this boot's question
#
#   Arms 0-4 are kept so the boot carries its own baseline: if arm 5 also reads
#   0xffffffff, the log still shows that the previous five were unchanged.
#
# THE INSTRUMENTS (after two repairs)
#
#   The measured window is prefilled with 0xa5a5a5a5 before each arm, so
#   `changed` counts dwords THAT submission wrote; and MATCH requires changed > 0
#   as well as the value, with MATCH-WITHOUT-A-WRITE as its own label.
#
# THE CMDLINE IS b513..b517's, BYTE FOR BYTE (247 B)
#
# WHAT FAILURE LOOKS LIKE
#
#   arm 5 MATCH                 -> per-draw program selection works. F4b-2a closes
#                                  and the fix is these two registers.
#   arm 5 fences < 4/4          -> one of these two writes is what b344 wedged on.
#                                  Then try OBJ_START alone, then OBJ_OFFSET alone.
#   arm 5 4/4 but white         -> the SP does not re-fetch even at a new address,
#                                  so the program is latched earlier than the draw;
#                                  the next surface is HLSQ/instruction-buffer mode.
#   arm 5 changed 0             -> the draw stopped writing entirely: compare with
#                                  arms 0-4, which should still show changed 256.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b517}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b517-b1.img"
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
SHOW='b517 minimal FS re-bind\|OP2 METAL: F4b-2a\|OP2 KMD: F4b-2a\|OP2 METAL: F4b-2a: arm \|OP2 FB: b512\|OP2 FB: msm8916\|OP2 FB: copy \|OP2 FB TL\|OP2 FB GEO\|OP2 FB SRC\|OP2 FB: now showing\|OP2 KMD: draw \|OP2 KMD: fill \|DISPLAY HAND-OFF\|booted to homescreen\|panic\|Panic\|assertion failed\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b517-preflight.strings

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
             "b517 minimal FS re-bind objoff 0x%08x" \
             "ca_uber_fragment_lp0_cp0_fo1"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b517 string \"$t\" -- the kernel build"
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

echo "=== b517: F4b-2a -- the two-register re-bind ==="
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
    echo "!! SKIP_ROOTFS=1 is NOT valid for b517: op2metal changed this round."
    echo "   The bundle on the device would be b513's, with no F4b-2a code in it,"
    echo "   and this boot would measure nothing while looking like a failure."
    exit 2
fi
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo9"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b517 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: b517 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b517-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b517, live capture ${LIVE_SECS}s ==="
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
# Six location arms (all expecting 0x80808080) plus one guard. Arm 5 is this
# boot's question; arms 0-4 are the baseline that says the rest did not move.
printf '      arm lines:            %s   (expect 6: arms 0-5)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... arm MATCH:        %s   (of 6)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm .* MATCH' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard REFUSED:        %s   (expect 1)\n' \
    "$(grep -ac 'REFUSED BY NAME (correct)' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard ACCEPTED wrong: %s   (must be 0)\n' \
    "$(grep -ac 'ACCEPTED (WRONG' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... MATCH-WITHOUT:    %s   (must be 0)\n' \
    "$(grep -ac 'MATCH-WITHOUT-A-WRITE' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      panic lines:          %s\n' \
    "$(grep -ac 'panic\|Panic' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
printf '      re-bind emitted:      %s   (expect >=1: the packets reached the ring)\n' \
    "$(grep -ac 'b517 minimal FS re-bind' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
echo "      the last re-bind the driver emitted:"
grep -a 'b517 minimal FS re-bind' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | tail -1 | sed 's/^/        /'
echo
echo "      ARM 5 IS THE QUESTION -- its fence count is the first answer:"
grep -a 'OP2 METAL: F4b-2a: arm 5 ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | sed 's/^/        /' | head -3
echo
echo "      and the five baselines, which must be unchanged from b516:"
grep -a 'OP2 METAL: F4b-2a: arm [0-4] ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | head -5 | sed 's/^/        /'
echo
echo "      the kernel's own view of the last arm (carries fsWhere and changed):"
grep -a 'OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | tail -2 | sed 's/^/        /'
echo
echo "    THE QUESTION FOR THE PANEL:"
echo "      a MID-GREY square at top left (dimmer than b513's white one)"
echo "        -> the two registers did it. Per-draw program selection works, and"
echo "           F4b-2a closes on arm 5."
echo "      the square still WHITE, and arm 5 shows fences 4/4"
echo "        -> the re-bind retired but the SP still ran the old program: the"
echo "           program is latched earlier than the draw, so the next surface is"
echo "           HLSQ control / instruction-buffer mode, not another address."
echo "      no square at all, or fences under 4/4 on arm 5"
echo "        -> one of the two writes is what b344 wedged on. The next boot tries"
echo "           OBJ_START alone, then OBJ_OFFSET alone."
echo
echo "    (screen: flash b517, bands OFF, LIVE ${LIVE_SECS}s)"
