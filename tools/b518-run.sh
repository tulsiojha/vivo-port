#!/bin/bash
#
# b518: WHAT IS THE FRAGMENT STAGE ACTUALLY READING -- the constant, or a latch?
#
# WHAT b517 SETTLED
#
#   The two address registers are SAFE. b517 emitted SP_FS_OBJ_OFFSET and
#   SP_FS_OBJ_START in the drawing submission, pointed the FS at a page the SP
#   had never fetched from, and the submission retired `fences 4/4` with
#   `changed 256/4096` -- so b344's wedge, which has stood since b344, is NOT
#   these two writes. And the box was still white: an address change does not
#   reload the program.
#
#   So the program is latched before the draw. That is now the whole question,
#   and there are two worlds it could be living in:
#
#     (A)  the SP executes a program it fetched once and will not re-fetch
#          -> the colour is that program's output, and the job is to make it
#             re-fetch
#     (B)  the white is not the fragment program's output at all
#          -> every instruction this project has aimed at the FS has been
#             aimed at the wrong stage
#
#   No instruction-page arm can separate those, because both predict white.
#
# ARM 6 -- MOVE THE CONSTANT, NOT THE INSTRUCTION
#
#     kFsConst     c0.xy = 0.28125  = texel 4,  the texture's WHITE half
#     kFsConstZero c0.xy = 0.78125  = texel 12, the texture's BLACK half
#
#   A fragment program that READS c0 changes colour when the load names the
#   block at page+128. A fragment program made of immediates -- and BOTH of
#   b514's programs are (0x3f800000 and 0x3f000000) -- cannot. So:
#
#     the box goes BLACK    the FS is running a const-reading program, i.e.
#                           kIr3FsProbe, which lives on the FS's OWN page.
#                           World (A), and the page is now known.
#     the box stays WHITE   the FS is running an immediate program, i.e.
#                           kIr3MovOne at the VS page's +984. World (A) again,
#                           and the LATCHED program is identified.
#
#   This arm moves an ADDRESS (page+0 -> page+128), so b436's per-address fetch
#   cache cannot answer for it -- which is exactly what every arm since b514
#   tripped over. b476 already measured the mechanism on the panel path: the
#   zero block turned a white rect black.
#
#   Its pass condition is "the value CHANGED", not a colour. kFsConstZero holds
#   a coordinate, not a colour, so naming an expected dword would be naming one
#   chosen after the fact.
#
# ARM 7 -- ARM 5 PLUS THE ONE PACKET WHOSE JOB IS TO LOAD A PROGRAM
#
#   a3xx.xml says BUFFER mode means "execute out of state memory", i.e. fetch
#   from OBJ_START -- so by the book, b517's fresh address should have worked.
#   What fd3 does that this driver has never done in a DRAWING submission is
#   CP_LOAD_STATE with CP_STATE_TYPE_SHADER, and b408 is the boot that says what
#   that packet means here: the upload carried kIr3MovOne, the page carried
#   kIr3FsProbe, and the PAGE program ran.
#
#   Read b408 as "the payload is not the program", NOT as "the packet does
#   nothing": the packet is the one thing that can tell the SP a program
#   changed, and BUFFER mode then refetches it from OBJ_START.
#
#     the box goes GREY     the latch was the absence of a load. F4b-2a closes
#                           on arm 7.
#     the box stays WHITE   the payload AND the address are both irrelevant.
#                           Then the FS is not executing this page at all and
#                           arm 6 says what it IS executing.
#
#   Arm 7 is LAST on purpose: it adds a packet b344 saw wedge the pipe, and a
#   wedge there must not cost the arms before it.
#
# THE EIGHT ARMS, in order, all with the same name (fo1, the 0.5 program)
#
#   0  page@984=0.5  upload=1.0        baseline, known white
#   1  upload=0.5    page@984=1.0      b515's arm
#   2  both=0.5                        b515's control
#   3  own page, no bind               b516's arm 3, known white
#   4  shared page offset 0            b516's arm 4, known white
#   5  own page + the two registers    b517's arm 5, known white, 4/4
#   6  CONST@128                       <-- this boot's first question
#   7  arm 5 + FS SHADER LOAD          <-- this boot's second question
#
#   Arms 0-5 are kept so the boot carries its own baseline: whatever arms 6 and
#   7 do, the log still shows that the six before them were unchanged.
#
# THE INSTRUMENTS
#
#   The measured window is prefilled with 0xa5a5a5a5 before each arm, so
#   `changed` counts dwords THAT submission wrote; MATCH requires changed > 0 as
#   well as the value, and arm 6 is judged on the change alone (CHANGED /
#   UNCHANGED), never against a colour chosen after the fact.
#
# THE CMDLINE IS b513..b517's, BYTE FOR BYTE (247 B)
#
# WHAT FAILURE LOOKS LIKE
#
#   arm 6 BLACK / changed 256      -> the FS reads c0 and samples the texture.
#                                     World (A) with kIr3FsProbe as the program.
#   arm 6 WHITE / changed 256      -> the FS runs an immediate: kIr3MovOne at
#                                     the VS page's +984. The latch is identified.
#   arm 6 changed 0                -> the const move broke the draw. Compare
#                                     with arms 0-5, which must still be 256.
#   arm 7 GREY / MATCH             -> F4b-2a closes. The load packet is the latch.
#   arm 7 fences < 4/4             -> the shader load is what b344 wedged on.
#                                     b344's bind is narrowed to one packet.
#   arm 7 WHITE / 4/4              -> neither address nor payload reaches the SP.
#                                     Arm 6 then says which program is running.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b518}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b518-b1.img"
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
SHOW='FS re-bind (arm \|OP2 METAL: F4b-2a\|OP2 KMD: F4b-2a\|OP2 METAL: F4b-2a: arm \|OP2 FB: b512\|OP2 FB: msm8916\|OP2 FB: copy \|OP2 FB TL\|OP2 FB GEO\|OP2 FB SRC\|OP2 FB: now showing\|OP2 KMD: draw \|OP2 KMD: fill \|DISPLAY HAND-OFF\|booted to homescreen\|panic\|Panic\|assertion failed\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b518-preflight.strings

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
             "b518 arm 7 FS shader load %u inst" \
             "ca_uber_fragment_lp0_cp0_fo1"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b518 string \"$t\" -- the kernel build"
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

echo "=== b518: F4b-2a -- the constant, or a latch ==="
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
    echo "!! SKIP_ROOTFS=1 is NOT valid for b518: op2metal changed this round."
    echo "   The bundle on the device would be b513's, with no F4b-2a code in it,"
    echo "   and this boot would measure nothing while looking like a failure."
    exit 2
fi
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo9"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b518 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: b518 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b518-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b518, live capture ${LIVE_SECS}s ==="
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
# Eight location arms plus one guard. Arms 0-5 are the baseline (all known
# white, all 4/4). Arm 6 is this boot's first question and is judged on the
# CHANGE alone; arm 7 is the second and is judged on 4/4 plus the colour.
#
# EVERY COUNT IS DOUBLED. The plugin's -commit runs once per PROCESS that loads
# it, and two do (SpringBoard and backboardd), so the whole arm set runs twice
# per boot. b518 measured 16 arm lines, 2 guard refusals and 10 re-binds for
# that reason -- and the two runs agreed on every arm, which makes each boot an
# internal replication rather than a single sample. The numbers below are the
# doubled ones.
printf '      arm lines:            %s   (expect 16: arms 0-7, twice)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... arm MATCH:        %s   (expect 0 or 2: only arm 7 can)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm .* MATCH$' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... arm CHANGED:      %s   (expect 2: arm 6, if the FS reads c0)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm 6 .* CHANGED$' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... arm UNCHANGED:    %s   (expect 0 or 2: arm 6, if it does not)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm 6 .* UNCHANGED$' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard REFUSED:        %s   (expect 2: one per process)\n' \
    "$(grep -ac 'REFUSED BY NAME (correct)' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard ACCEPTED wrong: %s   (must be 0)\n' \
    "$(grep -ac 'ACCEPTED (WRONG' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... MATCH-WITHOUT:    %s   (must be 0)\n' \
    "$(grep -ac 'MATCH-WITHOUT-A-WRITE' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      panic lines:          %s\n' \
    "$(grep -ac 'panic\|Panic' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
printf '      re-bind emitted:      %s   (expect >=8: arms 5 and 7, 2 draws\n' \
    "$(grep -ac 'FS re-bind (arm ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      shader load emitted:  %s   (expect >=4: arm 7 only)\n' \
    "$(grep -ac 'b518 arm 7 FS shader load' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
echo "      the last re-bind the driver emitted:"
grep -a 'FS re-bind (arm ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | tail -1 | sed 's/^/        /'
echo "      and the arm-7 shader load:"
grep -a 'b518 arm 7 FS shader load' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | tail -1 | sed 's/^/        /'
echo
echo "      ARM 6 IS THE FIRST QUESTION -- changed>0 says the draw still wrote:"
grep -a 'OP2 METAL: F4b-2a: arm 6 ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | sed 's/^/        /' | head -3
echo "      ARM 7 IS THE SECOND -- fences first, colour second:"
grep -a 'OP2 METAL: F4b-2a: arm 7 ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | sed 's/^/        /' | head -3
echo
echo "      and the six baselines, which must be unchanged from b517 (all white,"
echo "      all 256/4096):"
grep -a 'OP2 METAL: F4b-2a: arm [0-5] ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | head -6 | sed 's/^/        /'
echo
echo "      the kernel's own view of the last two arms (carries fsWhere):"
grep -a 'OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | tail -3 | sed 's/^/        /'
echo
echo "    THE QUESTION FOR THE PANEL:"
echo "      arm 6's reading is the answer to the whole of F4b-2a:"
echo "        BLACK  -> the FS is running a program that reads c0, i.e."
echo "                  kIr3FsProbe on the FS's OWN page. Then arm 7 is the fix"
echo "                  and the panel shows a GREY square."
echo "        WHITE  -> the FS is running an immediate: kIr3MovOne at the VS"
echo "                  page's +984. The latched program is identified, and the"
echo "                  next boot targets that page."
echo "        changed 0 -> the const move broke the draw, not the program."
echo "      and arm 7's fence count is a separate answer:"
echo "        under 4/4 -> the shader load is what b344 wedged on, and b344's"
echo "                     bind is now narrowed to ONE packet."
echo
echo "    (screen: flash b518, bands OFF, LIVE ${LIVE_SECS}s)"
