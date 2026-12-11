#!/bin/bash
#
# b514: F4b-2a -- THE FRAGMENT NAME SELECTS THE PROGRAM.
#
# WHAT b513 SETTLED
#
#   The display path is correct end to end. With CTL_FLUSH = 0x0003FFFF the pipe
#   latches and the panel shows what the driver writes:
#
#     b512: three horizontal bands, seen     -> the pipe latched
#     b513: a thin blue line at top + a white square at top left, seen
#
#   Those two objects are the F4a fill (2048 words of 0xff0000ff at offset 0 =
#   the top rows, full width) and the F4b-1 quad (64x64 at (0,0), 0xffffffff).
#   Both were predicted to within a pixel per row from the buffer geometry, and
#   both appeared. The same draw stream that produced diagonal dashes in b511
#   produced a clean square in b513, and the only thing that changed was the
#   flush mask -- so the shearing was entirely the display path.
#
#   The first GPU-drawn pixels this project has ever put on a panel are in b513.
#
# WHAT IS STILL UNPROVEN, AND WHY IT IS THE NEXT RUNG
#
#   F4b-1's criterion -- "a vertex program runs, a fragment program runs, and
#   the surface changes in a way the CPU can attribute to the geometry" -- was
#   met by b511. But every draw so far ran ONE hand-written fragment program,
#   placed at a FIXED offset, and nothing in the submission could change which
#   program ran. So the ladder's per-name half is untouched:
#
#     whether the programs the display list NAMES are the ones that RUN.
#
#   That is the question QuartzCore asks. It hands over a function name
#   (`ca_uber_vertex_lp0`, `ca_uber_fragment_lp0_cp0_fo0`), and a real driver
#   compiles THAT name. Ours has no compiler, so the honest substitute is a
#   table: name -> ir3, and a name outside the table is REFUSED rather than
#   silently mapped to entry 0.
#
# WHAT b514 CHANGES -- two things, and they are one experiment
#
#   a. KERNEL (OP2GPU8916.cpp + OP2AGX.cpp): a name table
#
#        ca_uber_fragment_lp0_cp0_fo0 -> kIr3MovOne   expect 0xffffffff
#        ca_uber_fragment_lp0_cp0_fo1 -> kIr3MovHalf  expect 0x80808080
#
#      OP2_KMD_SUB_SHADED carries fsName; the kernel resolves it, selects the
#      program that drawPrepare() places at the FS offset (984 = (128-5)*8), and
#      prints a MATCH/MISMATCH verdict. An unknown name is refused with
#      kIOReturnNotFound BEFORE any state is touched.
#
#   b. PLUGIN (OP2Metal.m): op2_shaded_once() submits three times into the SAME
#      64x64 box at (0,0), so each read-back is a statement about that
#      submission alone and cannot be inherited from the one before it:
#
#        fo0  expect 0xffffffff   (white)
#        fo1  expect 0x80808080   (mid grey)
#        fo9  UNKNOWN             -> a REFUSAL is the pass
#
# WHY THE TWO PROGRAMS CANNOT BE CONFUSED
#
#   kIr3MovHalf is kIr3MovOne with exactly ONE dword changed per instruction:
#   the f32 immediate 0x3f800000 (1.0) becomes 0x3f000000 (0.5). Same length,
#   same opcodes, same swizzles, same registers, no constants, no memory, no
#   fetch. So a different pixel between the two can only come from the program,
#   and 0x80808080 is what (0.5,0.5,0.5,0.5) gives under EVERY channel order --
#   so the prediction does not depend on anything still unknown about this pipe.
#
# WHY THE THIRD SUBMISSION EXISTS
#
#   Without it, "the lookup matched nothing and fell through to entry 0" would
#   look exactly like "fo0 selected entry 0": both give 0xffffffff. fo9 makes
#   the two distinguishable, because the pass condition there is a refusal.
#
#   A REFUSAL ARRIVES AS kIOReturnError FROM THE METHOD, not as success. The
#   plugin therefore judges the refusal case BEFORE it checks the transport --
#   an early `if (kr != KERN_SUCCESS) continue;` would swallow the very verdict
#   that case exists to print, and "no line" would read as "the table
#   defaulted". kIOReturnNotFound is included from <IOKit/IOReturn.h> rather
#   than typed out: the refusal status (0xe00002f0) and the method's error
#   (0xe00002bc) differ by one byte.
#
# THE CMDLINE IS b513'S, BYTE FOR BYTE
#
#   One variable against b513: the submission path. `cpus=2` is present and
#   load-bearing (see the preflight), `metal=2` is present, op2fb_bands is
#   absent so the copy's own output still reaches the panel.
#
# WHAT FAILURE LOOKS LIKE
#
#   fo0 MISMATCH, fo1 MISMATCH   -> the program placed at 984 is not the one
#                                   executed. Compare the two `first` values:
#                                   both 0xffffffff means selection is inert;
#                                   both 0xa5a5a5a5 means nothing drew.
#   fo0 MATCH, fo1 MISMATCH      -> the name resolves but drawPrepare() does not
#                                   re-copy, or the page is cached per address
#                                   (see the FETCH-IS-CACHED-PER-ADDRESS rule).
#   fo9 ACCEPTED                 -> the table defaulted. This is the one failure
#                                   the rung exists to exclude.
#   no F4b-2a lines at all       -> the plugin never reached op2_fill_once, or
#                                   the rootfs was not flashed.
#   boot loop at ~6 s            -> cpus=2 went missing. Preflight blocks it.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b514}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b514-b1.img"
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
SHOW='OP2 METAL: F4b-2a\|OP2 KMD: F4b-2a\|OP2 FB: b512\|OP2 FB: msm8916\|OP2 FB: copy \|OP2 FB TL\|OP2 FB GEO\|OP2 FB SRC\|OP2 FB: now showing\|OP2 KMD: draw \|OP2 KMD: fill \|DISPLAY HAND-OFF\|booted to homescreen\|panic\|Panic\|assertion failed\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b514-preflight.strings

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
             "F4b-2a fs \"%s\" prog %d expect 0x%08x" \
             "ca_uber_fragment_lp0_cp0_fo0" \
             "ca_uber_fragment_lp0_cp0_fo1"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b514 string \"$t\" -- the kernel build"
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

echo "=== b514: F4b-2a -- the fragment name selects the program ==="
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
    echo "!! SKIP_ROOTFS=1 is NOT valid for b514: op2metal changed this round."
    echo "   The bundle on the device would be b513's, with no F4b-2a code in it,"
    echo "   and this boot would measure nothing while looking like a failure."
    exit 2
fi
for s in "F4b-2a:" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo9"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b514 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: b514 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b514-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b514, live capture ${LIVE_SECS}s ==="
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
# Every number this block prints is one the text asserts. A count without its
# denominator has been misread both ways in this project, so the MATCH count is
# printed against the number of SHADED submissions the plugin makes (2).
printf '      F4b-2a kernel verdicts: %s   (expect 2: fo0 and fo1)\n' \
    "$(grep -ac 'OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... MATCH:              %s   (expect 2)\n' \
    "$(grep -ac 'OP2 KMD: F4b-2a fs .* MATCH' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ... MISMATCH:           %s   (must be 0)\n' \
    "$(grep -ac 'OP2 KMD: F4b-2a fs .* MISMATCH' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      name REFUSED:           %s   (expect 1: fo9)\n' \
    "$(grep -ac 'F4b-2a name .* REFUSING' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin REFUSED verdict: %s   (expect 1)\n' \
    "$(grep -ac 'REFUSED BY NAME (correct)' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin ACCEPTED (wrong): %s  (must be 0)\n' \
    "$(grep -ac 'ACCEPTED (WRONG' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      CTL_FLUSH line:         %s\n' \
    "$(grep -ac 'b512 CTL_FLUSH' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      scanout ON:             %s\n' \
    "$(grep -ac 'msm8916 scanout ON' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      copy lines:             %s\n' \
    "$(grep -ac 'OP2 FB: copy ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin loaded:          %s\n' \
    "$(grep -ac 'OP2 METAL: plugin loaded' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      panic lines:            %s\n' \
    "$(grep -ac 'panic\|Panic' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
echo "      the two read-backs, side by side (this is the whole rung):"
grep -a 'OP2 KMD: F4b-2a fs ' "/tmp/${TAG}-live.log" 2>/dev/null \
    | tr -d '\r' | sed 's/^/        /'
echo
echo "    THE QUESTION FOR THE PANEL:"
echo "      a small MID-GREY square at top left (dimmer than b513's white one),"
echo "      with the thin blue line at the top unchanged"
echo "        -> the name selected the program, on the panel. F4b-2a is closed;"
echo "           next is F4b-2b (the same for vsName) and the wider ca_uber_* set."
echo "      the square still WHITE, and the log says fo1 MISMATCH"
echo "        -> the name resolves but the placed program does not execute:"
echo "           check whether the shader page is cached per address."
echo "      the square still white, and the log says both MATCH"
echo "        -> 0.5 is being clamped to 1.0 somewhere in the output path;"
echo "           the read-back and the panel would disagree."
echo "      no square at all"
echo "        -> compare 'copy ... dst_nz=' and 'now showing' above: the draw"
echo "           may have run into a surface that is no longer displayed."
echo
echo "    (screen: flash b514, bands OFF, LIVE ${LIVE_SECS}s)"
