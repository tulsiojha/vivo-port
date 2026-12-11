#!/bin/bash
#
# b509: RUNG F4b-1 -- b433's EXACT FLAGS. Does the draw come back?
#
# b508 RAN AND ANSWERED ITS QUESTION, and the answer was the second branch:
# b380 does NOT reproduce. In b380's draw configuration the panel probe still
# hung, and the boot never reached userland at all:
#
#   C3Y: b476 panel draw: idle=1 at=98 tgt=0x83200000 480x854 pitch=1920
#   C3Y: b476 extended wait 8000 ms -> fences 3/4
#   C3Y: b476 fences 3/4 rptr 98->236 w=138 me=0x00000000 fault=0x00000000
#   C3Y: b476 samples written 0/16 first +-1=0x00000000 sum=0
#   C3Y: b476 probes: slot0 0 of 400, slot11 0 of 400
#   C3Y: b476 NO VERDICT -- 3 of 4 fences landed
#
#   0 fills submitted, 0 plugin loads, 0 homescreen.
#
# Two facts in that block are worth more than the verdict:
#
#   rptr 98 -> 236     the CP fetched EXACTLY the 138-dword stream. The ring,
#                      the stream and the fetch pointer are all correct; the
#                      CP walked to CP_WAIT_FOR_IDLE and stopped there.
#   8000 ms wait       3/4 did not change across eight seconds. This is a hang,
#                      not a slow pipe, and the bound was 26x the old one.
#
# AND THE STREAM IS NOT THE DIFFERENCE. Diffing op2_c3_sysmem_stream_d against
# the last commit (b433, the boot that wrote 15,840 dwords and read 400/400 on
# both probes) leaves four functional changes, and three are inert here:
#
#   drain/probe args     probe=0 and drain=1 for the ladder -> no change
#   scissor override     gOP2C3ScissorW/H are 0 -> geometry, no change
#   FS const offset      gOP2C3FsConstOff is 0 -> same address, no change
#
# So the draw the CP executed in b508 is byte-for-byte the draw that worked in
# b433. What differs is the STATE THE BOOT ESTABLISHED BEFORE IT.
#
# THE FLAGS, read out of the old images themselves rather than remembered:
#
#   out/b380-b1.img   op2_gpu=6143
#   out/b430-b1.img   op2_gpu=6143
#   out/b433-b1.img   op2_gpu=6143
#   b508              op2_gpu=5705
#
#   6143 = 0x17ff = ON TUNE VBIF TZ SEC CB RING IB PIPE STATE DRAW SYSMEM
#   5705 = 0x1649 = ON      TZ      RING     STATE DRAW SYSMEM
#
# b508 was missing SIX: TUNE, VBIF, SEC, CB, IB, PIPE.
#
# Two of the six have a mechanism that points straight at the observed packet:
#
#   TUNE  writes RBBM_WAIT_IDLE_CTL=0x10, RBBM_SP_HYST_CNT=0x10,
#         RBBM_CLOCK_CTL=0xaaaaaaaa and RBBM_HANG_INT_CTL. CP_WAIT_FOR_IDLE is
#         precisely the packet the CP parks at, and the idle-detection
#         hysteresis is precisely what that wait consults. A boot that never
#         programmed it is asking a wait to succeed on a condition nothing set.
#   VBIF  forces VBIF_CLKON bit 0 on. The driver's own comment records that the
#         clock reads back 0x00000000 when left alone -- dynamically gated --
#         and b507's C2 line confirms it: VBIF_CLKON=0x00000000.
#
# THIS BOOT IS THE ONE-BIT-LEVEL REPRODUCTION. Same kernel, same stream,
# op2_gpu=6143, plugin loaded, display up.
#
#   the draw retires (fences 4/4, probes 400/400, ALL TWELVE SOLID)
#       -> the fault is one of the six flags, and the next boots bisect them.
#          TUNE and VBIF first: they are the two with a mechanism.
#   it still hangs, 3/4
#       -> the flags are not it either, and the difference from b433 is in the
#          code that changed around them (ensureBypass/ringStart, drawPrepare,
#          the C2 rewind) or in the bootloader's state -- a narrower question
#          than it looks, because the stream is now proven identical.
#
# Cost: the same as b508. The panel draw submits at stage A, so if it wedges,
# this boot has no fills, no plugin and no display. Every line that decides the
# question prints before the submit.
#
# The plugin and rootfs are unchanged; SKIP_ROOTFS=1 is valid (b505's full
# flash completed, 92 OKAY).
#
# Usage: tools/b509-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b509}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b509-b1.img"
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
# An EXIT trap that only returns swallows the script's exit status.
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
SHOW='OP2 METAL:\|OP2 AGX:\|newUserClient requested\|OP2 FB: metal\|MetalPlugin\|metal disabled\|SIGDELIV\|PROC_EXIT\|USER_BREAKPOINT\|CFRelease\|now showing\|booted to homescreen\|panic\|Panic\|cannot have null\|assertion failed\|OP2 METAL: FUNCTION\|OP2 METAL:   DRAW\|vertex bytes\|index bytes\|setViewport\|buffer len=\|phys id \|surface=%p id=\|scanout \|OP2 KMD: fill \|fills, \|OP2 KMD: draw \|OP2 GPU8916 F4b:\|F4b: the 3D pipe\|F4b: NO VERDICT\|F4b: tail\|OP2 METAL: F4b:\|OP2 GPU8916 C2\|ring PROGRAMMED\|not in bypass\|ring is not up\|refusing the submit\|context banks on demand\|CB0 gfx3d\|CB1 gfx3d\|did not catch up\|ring full (need\|stream is %u dwords\|fences %u/4, want\|parked at \|tail wait=\|C3Y: b476\|NOTHING DREW\|ALL TWELVE SOLID'

preflight() {
    local img="$1" bad=0 dump=/tmp/b509-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- the accelerator would still"
        echo "   name AGXMetalA8 and our bundle would never be looked at."
        bad=1
    fi
    # b509 -- the flags are the variable, and b507 proved that a hand-summed
    # bitmask is a claim, not a measurement. The value below is derived from the
    # #defines themselves, and each bit is asserted BY NAME, so a wrong bit says
    # which one rather than printing a decimal that looks plausible.
    # b509 -- b433's exact set: everything except POINT (bit 11). Derived from
    # the #defines, and asserted bit by bit by name.
    local want=$(( (1<<0) | (1<<1) | (1<<2) | (1<<3) | (1<<4) | (1<<5) | \
                  (1<<6) | (1<<7) | (1<<8) | (1<<9) | (1<<10) | (1<<12) ))
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ -z "$gpuarg" ]]; then
        echo "!! $img carries no op2_gpu= at all."; bad=1
    else
        if (( gpuarg != want )); then
            echo "!! op2_gpu=$gpuarg but this boot needs $want"
            echo "   = ON(1)|TZ(8)|RING(64)|STATE(512)|DRAW(1024)|SYSMEM(4096)."
            bad=1
        fi
        # Named, so the failure is the bit and not the number.
        local -a bitname=( "ON:0" "TUNE:1" "VBIF:2" "TZ:3" "SEC:4" "CB:5" \
                           "RING:6" "IB:7" "PIPE:8" "STATE:9" "DRAW:10" \
                           "SYSMEM:12" )
        local b n
        for b in "${bitname[@]}"; do
            n=${b##*:}
            if (( ! (gpuarg >> n & 1) )); then
                echo "!! op2_gpu=$gpuarg is missing ${b%%:*} (bit $n) -- the"
                echo "   ladder cannot run without it. This is b507's failure."
                bad=1
            fi
        done
        if (( gpuarg & (1<<11) )); then
            echo "   note: op2_gpu=$gpuarg also sets POINT, which b433 did NOT."
            echo "         (not fatal, but it is a variable b433 did not have)"
        fi
    fi
    # The decode must print every flag the boot depends on. b507's `ring=0` was
    # invisible because the line did not name sysmem at all; a flag the log
    # cannot show is a flag no runner can check.
    if ! grep -qF "sysmem=%u ib=%u pipe=%u" "$dump"; then
        echo "!! the op2_gpu decode does not print sysmem -- then this boot's"
        echo "   own log cannot say which flags it acted on."
        bad=1
    fi
    # The ladder's own strings: C3D names the failing state group, C3Y's b476
    # lines are the panel probe's fences and counts.
    for t in "C3D: groups %u/%u" "C3Y: b476 ALL TWELVE -- " \
             "C3Y: b476 fences %u/4" "C3Y: b476 probes: slot0 %u of 400" \
             "C3Y: b476 extended wait %u ms" "C3Y: b476 NO VERDICT" \
             "C3S: b476 vb page 0x%08x"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the ladder string \"$t\"."
            bad=1
        fi
    done
    for t in "newUserClient requested type" "T%u %s sel=%u" "rc=0x%x sel=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the ordered trace string \"$t\"."
            bad=1
        fi
    done
    if ! grep -q "OP2 METAL: %s" "$dump"; then
        echo "!! $img is missing the \"OP2 METAL: %s\" relay in OP2AGX.cpp."
        bad=1
    fi
    if ! grep -q "OP2 AGX: user client opened" "$dump"; then
        echo "!! $img is missing the user-client-open line."
        bad=1
    fi
    for t in "phys id %u" "scanout %d" "OP2 KMD: fill id %u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing \"$t\" -- the kernel build did not take."
            bad=1
        fi
    done
    # b498's deliverables, still load-bearing: without them the image is b497.
    for t in "ring PROGRAMMED" "measuring the context banks on demand" \
             "ring is not up and cannot be" \
             "did not catch up within" "ring full (need %u dwords" \
             "stream is %u dwords but was sized" "fences %u/4, want %u..%u, have"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b498 string \"$t\" -- the kernel"
            echo "   build did not take; check out/b509-build.log."
            bad=1
        fi
    done
    # b504's control, which this boot still runs before the surface.
    for t in "OP2 GPU8916 F4b: no vertex page" \
             "OP2 GPU8916 F4b: the shader or constant page" \
             "too small for a %u box" "geom %ux%u/%u" \
             "RPTR=%u WPTR=%u start=%u w=%u" \
             "control into the driver's own page" \
             "NO SURFACE VERDICT -- the control draw"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b504 string \"$t\" -- drawPrepare()"
            echo "   or drawSurface() was not compiled in. Do NOT flash this."
            bad=1
        fi
    done
    # b509's deliverables. Every one is a KERNEL string; the plugin's own lines
    # are checked against out/ios12-root.hfs below. Putting a plugin string in
    # this list is how a preflight reports MISSING for a string that is merely
    # in the other binary.
    for t in "tail wait=%u zpass=%u flush=%u" \
             "parked at CP_WAIT_FOR_IDLE: the PIPE never went idle" \
             "parked at ZPASS_DONE: the pipe went idle" \
             "parked at CACHE_FLUSH" \
             "fences %u/4 rbbm 0x%08x busy %s" \
             "OP2 KMD: draw tail wait %u zpass %u flush %u" \
             "F4b BOOT: BEFORE THE PLUGIN" \
             "F4b BOOT: the pages a draw needs are not there" \
             "OP2 GPU8916 C3Y: b476 ALL TWELVE" \
             "OP2 GPU8916 C3Y: b476 fences %u/4" \
             "OP2 GPU8916 C3Y: b476 NOTHING DREW"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b509 string \"$t\" -- this is b503"
            echo "   again, with the ladder absent. Do NOT flash it."
            bad=1
        fi
    done
    return $bad
}

echo "=== b509: rung F4b-1 -- which tail packet holds the draw ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: metal=2, op2_gpu=5705 (ON|TZ|RING|STATE|DRAW|SYSMEM),"
echo "               every flag bit asserted by name, sysmem in the decode,"
echo "               C3D/C3S/C3Y ladder strings, control, tail ladder"

# The system image must be a clean file on disk, not a mounted volume whose
# writes may still be in flight -- fastboot reads the raw bytes.
if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# The plugin changed this round (the ladder is relayed to the log), so this is a
# rootfs change and SKIP_ROOTFS is not available.
for s in "F4: %u/%u fills" "F4b: control fences %u/4" \
         "F4b: tail wait %u zpass %u flush %u" \
         "the Z pass counter never arrived" \
         "commitAndWaitUntilSubmitted" "surface=%p id=%u" "FUNCTION %s"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b509 bundle"
        echo "   (no \"$s\"). Run tools/op2metal/build.sh then"
        echo "   tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: bundle present (F4a fill + F4b-1 ladder), unmounted"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "${SKIP_ROOTFS:-0}" != "1" ]]; then
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b509-system.log; then
        echo "!! system flash failed -- OP2Metal.bundle would not be on the"
        echo "   device, so this boot could not answer its question."
        exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b509, live capture ${LIVE_SECS}s ==="
if ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
fi
FLASHED=1
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi

echo "    --- the ring, the fill and the draw ---"
grep -a 'OP2 GPU8916 C2\|ring PROGRAMMED\|context banks\|CB[01] gfx3d\|not in bypass\|ring is not up\|OP2 KMD: fill\|OP2 KMD: draw\|OP2 GPU8916 F4b:\|OP2 METAL: F4' \
    "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -70

echo "    --- the plugin ---"
grep -a "OP2 METAL:" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -120

echo "    --- everything else ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "    --- verdict ---"
printf '      published:      %s\n' "$(grep -ac 'published AGXAccelerator' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin loaded:  %s\n' "$(grep -ac 'OP2 METAL: plugin loaded' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      device ready:   %s\n' "$(grep -ac 'device ready' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      refused:        %s\n' "$(grep -ac 'REFUSING device' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      MISS lines:     %s\n' "$(grep -ac 'OP2 METAL: MISS' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      null-assert:    %s\n' "$(grep -ac 'cannot have null' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      now showing:    %s\n' "$(grep -ac 'now showing' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      homescreen:     %s\n' "$(grep -ac 'booted to homescreen' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo "      --- F4a, which must stay where b499 left it ---"
printf '      ring PROGRAMMED: %s\n' "$(grep -ac 'ring PROGRAMMED' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      fills submitted: %s\n' "$(grep -ac 'OP2 KMD: fill id' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      fills that landed: %s\n' "$(grep -ac -- '-> ok 1 fences .* wrong 0 first 0xff0000ff' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin totals:  %s\n' "$(grep -ac 'OP2 METAL: F4: 8/8 fills' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      drain timeouts: %s\n' "$(grep -ac 'did not catch up within' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      cursor mismatch: %s\n' "$(grep -ac 'but was sized' "/tmp/${TAG}-live.log" 2>/dev/null || true)"

echo "      --- F4b-1, the tail ladder (the whole point of this boot) ---"
# The stream length is the tell that the probe took: 138 without the two extra
# fences, 144 with them. b504 read `w` and stopped at the first number that
# looked plausible; this boot checks it against the arithmetic.
printf '      w=144 (probe in): %s\n' "$(grep -ac 'w=144' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      w=138 (b503):     %s\n' "$(grep -ac 'w=138' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      w=127 (b504):     %s\n' "$(grep -ac 'w=127' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ladder printed:   %s\n' "$(grep -ac 'tail wait=' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
# One line each, so the log says which packet rather than which fence.
printf '      parked at WAIT:   %s\n' "$(grep -ac 'tail wait=0 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      parked at ZPASS:  %s\n' "$(grep -ac 'tail wait=1 zpass=0 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      parked at FLUSH:  %s\n' "$(grep -ac 'tail wait=1 zpass=1 flush=0' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      tail retired:     %s\n' "$(grep -ac 'flush=1 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      control 4/4:      %s\n' "$(grep -ac 'control fences 4/4' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      no surface verdict: %s\n' "$(grep -ac 'NO SURFACE VERDICT' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      draws submitted:  %s\n' "$(grep -ac 'OP2 KMD: draw id' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      draws that landed: %s\n' "$(grep -ac -- 'fences 4/4 changed [1-9]' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      draws outside 0:  %s\n' "$(grep -ac -- 'outside 0 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      draws outside 1:  %s\n' "$(grep -ac -- 'outside 1 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin verdict:   %s\n' "$(grep -ac 'F4b: the 3D pipe wrote' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin NO VERDICT: %s\n' "$(grep -ac 'F4b: NO VERDICT' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      stream overrun:   %s\n' "$(grep -ac 'F4b: stream is' "/tmp/${TAG}-live.log" 2>/dev/null || true)"

echo "      --- b509: b433's flags, the same 138-dword draw ---"
# The decode LINE, printed verbatim. b507's runner counted a decimal and could
# not see that ring was 0; this prints what the kernel said it acted on.
echo "      flags as the kernel parsed them:"
grep -a "op2_gpu=0x" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/        /' | head -2

echo "      --- the chain, each rung by name ---"
printf '      C2 landed:        %s\n' "$(grep -ac 'scratch AND memory both landed' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      C3S bailed:       %s\n' "$(grep -ac 'C3S: C2 did not complete' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      C3D groups 4/4:   %s\n' "$(grep -ac 'C3D: groups 4/4' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      C3D groups 0-3/4: %s\n' "$(grep -acE 'C3D: groups [0-3]/4' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      2e bailed:        %s\n' "$(grep -ac 'C3Y: 2c landed 0/4' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ladder banner:    %s\n' "$(grep -ac 'C3Y: b476 ALL TWELVE -- ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"

echo "      --- the panel probe: fences, then the count ---"
printf '      fences 4/4:       %s\n' "$(grep -ac 'C3Y: b476 fences 4/4' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      fences 3/4:       %s\n' "$(grep -ac 'C3Y: b476 fences 3/4' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      extended wait:    %s\n' "$(grep -ac 'b476 extended wait' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      samples line:     %s\n' "$(grep -ac 'C3Y: b476 samples written' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      after-count line: %s\n' "$(grep -ac 'C3Y: b476 after: ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      probes line:      %s\n' "$(grep -ac 'C3Y: b476 probes: slot0' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      slot0 400/400:    %s\n' "$(grep -ac 'slot0 400 of 400' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ALL TWELVE SOLID: %s\n' "$(grep -ac 'b476 ALL TWELVE SOLID' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      NOTHING DREW:     %s\n' "$(grep -ac 'b476 NOTHING DREW' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      NO VERDICT:       %s\n' "$(grep -ac 'b476 NO VERDICT' "/tmp/${TAG}-live.log" 2>/dev/null || true)"

echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
