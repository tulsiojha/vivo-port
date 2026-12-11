#!/bin/bash
#
# b501: RUNG F4b-1, SECOND ATTEMPT -- THE SURFACE WITH A COHERENT TARGET.
#
# b500 ASKED THE QUESTION AND THE ANSWER WAS A WEDGE. It pointed the proven
# draw stream at surface 2 and described the target as 64x64 AT THE SURFACE'S
# PITCH (5120 B = 1280 px a row):
#
#   OP2 GPU8916 F4b: draw id 2 phys 0xb1261000 1242x2208 pitch 5120 box 64
#       -> ok 0 fences 3/4 changed 0/4096 outside 0 (nz 1920/1920) 485129 us
#   OP2 GPU8916 F4: CP did not catch up within 128 ms (RPTR=6464 WPTR=7163)
#   ... 29 of those, RPTR frozen at 6464 the whole time ...
#   OP2 KMD: fill id 3 ... -> ok 1 fences 0/4 wrong 256     (every later submit)
#   9 plugin loads, 0 "booted to homescreen"
#
# So FBDIM said "this buffer is 64 px wide" while BUF_INFO said "each row is
# 1280 px from the next". Those two disagree about where row 1 begins, the pipe
# never went idle, CP_WAIT_FOR_IDLE parked the CP for ever, and SpringBoard
# crash-looped exactly as it did in b498.
#
# THIS BOOT REMOVES THE DISAGREEMENT INSTEAD OF ARGUING ABOUT IT. The geometry
# is kGeom64 -- 64x64 at pitch 256 B = 64 px -- which is the target description
# the 3D pipe has drawn with since b420 and which b382 measured writing 4097
# dwords. Only the ADDRESS moves: it is the surface's. The RB then writes
# base + y*64 + x dwords for y,x < 64, i.e. the surface's first 16 KB,
# contiguously.
#
#   it draws       the surface is reachable by the RB, and b500's wedge was
#                  the incoherent target description. The next question is
#                  then how to describe a wide target -- FBDIM = the surface's
#                  own w/h with the box as a scissor, which is what
#                  gOP2C3ScissorW/H exist for.
#   it wedges too  the ADDRESS is the problem and not the geometry: a fill
#                  reaches this memory (F4a) and the RB does not. That is a
#                  fact about the target, and F4b would need a different one.
#
# THREE INSTRUMENT DEFECTS FROM b500, ALL FIXED HERE, AND EACH ONE COST A BOOT
#
#  1. `ok` meant two things on adjacent lines. The kernel printed
#     `-> ok 0` for `landed == 4` while OP2 KMD printed `-> ok 1` for the
#     return value, on the same submission. The kernel line now says `fences`
#     and nothing else; the return value appears only where it is one.
#  2. drawSurface waited on a CONSTANT 300 ms (op2_c3_sysmem_run's poll) and
#     then reported `fences 3/4` as if that were a verdict. b424 already paid
#     for this exact mistake: the panel draw needed 2.6 s and was called dead
#     at 300 ms. The wait now scales with box*box/8 ms and re-reads the four
#     dwords.
#  3. `fences 3/4` was printed without the four dwords, without RPTR/WPTR and
#     without the fault registers -- so "still running" and "stopped for ever"
#     were indistinguishable. All three are printed now, and RPTR is what
#     separates them: b500's RPTR was frozen while WPTR advanced, which is the
#     definition of a wedge and was visible only in the NEXT process's log.
#
# What success looks like
#   OP2 GPU8916 C2: ring PROGRAMMED ...
#   OP2 GPU8916 F4b: draw id 2 phys 0x... 1242x2208 pitch 5120 box 64
#                    geom 64x64/256 fences 4/4 changed N/4096 box r..-..
#                    c..-.. outside 0 (nz A/A) first 0x........
#   OP2 METAL: F4b: the 3D pipe wrote N/4096 dwords ...
#   the panel keeps its blue hairline (F4a); the 16 KB block is the F4b-1 pixel
#
# What failure looks like
#   "fences 3/4 ... RPTR=<x> WPTR=<y>" with RPTR not advancing
#                                 the RB accepted the address and never
#                                 finished; the fault/int/me registers on the
#                                 same line say which block stopped
#   "changed 0/4096" with 4/4     the pipe ran to completion and wrote nothing
#                                 into the surface -- the address decoded but
#                                 the writes went elsewhere
#   "outside 1"                   the writes went elsewhere INSIDE the surface,
#                                 which is a stride bug and not an address bug
#   "no vertex page"              drawPrepare() did not make the pages
#
#
# Usage: tools/b501-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b501}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b501-b1.img"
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
SHOW='OP2 METAL:\|OP2 AGX:\|newUserClient requested\|OP2 FB: metal\|MetalPlugin\|metal disabled\|SIGDELIV\|PROC_EXIT\|USER_BREAKPOINT\|CFRelease\|now showing\|booted to homescreen\|panic\|Panic\|cannot have null\|assertion failed\|OP2 METAL: FUNCTION\|OP2 METAL:   DRAW\|vertex bytes\|index bytes\|setViewport\|buffer len=\|phys id \|surface=%p id=\|scanout \|OP2 KMD: fill \|fills, \|OP2 KMD: draw \|OP2 GPU8916 F4b:\|F4b: the 3D pipe\|F4b: NO VERDICT\|OP2 METAL: F4b:\|OP2 GPU8916 C2\|ring PROGRAMMED\|not in bypass\|ring is not up\|refusing the submit\|context banks on demand\|CB0 gfx3d\|CB1 gfx3d\|did not catch up\|ring full (need\|stream is %u dwords\|fences %u/4, want\|no vertex page\|not a multiple of 32\|too small for a\|not reachable with a 32-bit'

preflight() {
    local img="$1" bad=0 dump=/tmp/b501-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- the accelerator would still"
        echo "   name AGXMetalA8 and our bundle would never be looked at."
        bad=1
    fi
    # The boot arg is part of the experiment. b496 shipped op2_gpu=65 and the
    # kernel parsed 0x41, so both are checked: the image must ASK for the ring
    # and only the ring, and the TZ bit must be clear or this boot would prove
    # nothing about the ring standing alone.
    if ! grep -q "op2_gpu=65 " "$dump"; then
        echo "!! $img does not carry op2_gpu=65 -- the ring is not requested."
        bad=1
    fi
    # The first version of this check grepped `op2_gpu=6[4-9] `, which matches
    # 65 itself and flagged the correct cmdline. Bits 3/4/5 (TZ, SEC, CB) are
    # 56 in decimal, so ask the number instead of guessing at its spelling.
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ -n "$gpuarg" ]] && (( gpuarg & 56 )); then
        echo "   note: op2_gpu=$gpuarg carries TZ/SEC/CB bits ($(( gpuarg & 56 )));"
        echo "         this boot is meant to prove the ring alone. (not fatal)"
    fi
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
    # The F3 line and the F4 selector, as before.
    for t in "phys id %u" "scanout %d" "OP2 KMD: fill id %u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing \"$t\" -- the kernel build did not take."
            bad=1
        fi
    done
    # b498's deliverables. Without these the image is b497 again and the
    # boot would answer last round's question. mkimages repackages whatever
    # kernel is on disk, so a FAILED build would be flashed silently.
    for t in "ring PROGRAMMED" "measuring the context banks on demand" \
             "ring is not up and cannot be" \
             "did not catch up within" "ring full (need %u dwords" \
             "stream is %u dwords but was sized" "fences %u/4, want %u..%u, have"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b498 string \"$t\" -- the kernel"
            echo "   build did not take; check build-msm8916.log."
            bad=1
        fi
    done
    # b501's deliverables. mkimages repackages whatever kernel is on disk, so a
    # FAILED build would be flashed silently -- and every one of these strings
    # is a path the boot would take instead of drawing.
    # Every one of these is a KERNEL string. The plugin's own lines are checked
    # against out/ios12-root.hfs further down, and putting one of them here is
    # how a preflight reports MISSING for a string that is merely in the other
    # binary -- the same mistake as a FORMAT string in a SHOW filter.
    # b501's list is NOT b500's. b500 checked "not a multiple of 32", which was
    # the check that refused a surface whose pitch could not be packed into
    # BUF_INFO -- and b501 no longer puts the surface's pitch into BUF_INFO at
    # all (kGeom64's 256 does), so that path is gone by design and checking for
    # it would fail a correct image. What replaced it is the geometry the stream
    # actually used, which the verdict line now prints.
    for t in "OP2 GPU8916 F4b: no vertex page" \
             "OP2 GPU8916 F4b: the shader or constant page" \
             "too small for a %u box" \
             "geom %ux%u/%u" \
             "RPTR=%u WPTR=%u start=%u w=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b501 string \"$t\" -- the kernel"
            echo "   build did not take, or drawPrepare()/drawSurface() were"
            echo "   not compiled in. Do NOT flash this image."
            bad=1
        fi
    done
    return $bad
}

echo "=== b501: rung F4b-1 -- the 3D pipe draws into surface 2 ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: metal=2, op2_gpu=65, ordered trace, OP2 METAL relay,"
echo "               F3 surface line, F4 selector, ensureBypass + ring PROGRAMMED"

# The system image must be a clean file on disk, not a mounted volume whose
# writes may still be in flight -- fastboot reads the raw bytes.
if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# The plugin is unchanged this round, so the same bundle strings identify it.
for s in "F4: %u/%u fills" "F4b: draw id %u" "the 3D pipe wrote %u/%u dwords" \
         "commitAndWaitUntilSubmitted" "surface=%p id=%u" "FUNCTION %s"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b501 bundle"
        echo "   (no \"$s\"). Run tools/op2metal/build.sh then"
        echo "   tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: bundle present (F4a fill + F4b-1 draw), unmounted"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "${SKIP_ROOTFS:-0}" != "1" ]]; then
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b501-system.log; then
        echo "!! system flash failed -- OP2Metal.bundle would not be on the"
        echo "   device, so this boot could not answer its question."
        exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b501, live capture ${LIVE_SECS}s ==="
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
    "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -60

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
echo "      --- F4a, the numbers the question is about ---"
printf '      bypass measured: %s\n' "$(grep -ac 'context banks on demand' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      contexts in bypass: %s\n' "$(grep -ac 'are in BYPASS' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ring PROGRAMMED: %s\n' "$(grep -ac 'ring PROGRAMMED' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ring refused:   %s\n' "$(grep -ac 'NOT starting the ring\|not in bypass\|ring is not up' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      fills submitted: %s\n' "$(grep -ac 'OP2 KMD: fill id' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
# `-> ok 1 ` alone is not a landed fill: a submission can be accepted and then
# write nothing. b497's first version of this line counted `wrong 0 first` and
# reported 3, but one of those three was a fill that was REFUSED (ok 0) and
# printed `wrong 0` only because it never ran. A verdict has to test the whole
# claim on ONE line.
printf '      fills that landed: %s\n' "$(grep -ac -- '-> ok 1 fences .* wrong 0 first 0xff0000ff' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      fills ok:       %s\n' "$(grep -ac -- '-> ok 1 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      fences 4/4:     %s\n' "$(grep -ac 'fences 4/4' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin totals:  %s\n' "$(grep -ac 'OP2 METAL: F4: 8/8 fills' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
# The two numbers that decide THIS boot: the drain never timed out, and the ring
# never refused. Both are printed rather than assumed, because "8 of 8 landed"
# and "the drain worked" are different claims -- eight chunks can land with the
# drain still failing every time if the CP happened to be idle.
printf '      drain timeouts: %s\n' "$(grep -ac 'did not catch up within' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      ring full:      %s\n' "$(grep -ac 'ring full (need' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
# The index bug's own detector: a stream whose length disagrees with `need`.
# It should be 0. If it is not, the fix is wrong and the ring was not touched.
printf '      cursor mismatch: %s\n' "$(grep -ac 'but was sized' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      fence detail:   %s\n' "$(grep -ac 'fences %u/4, want' "/tmp/${TAG}-live.log" 2>/dev/null | head -1 || true)"

echo "      --- F4b-1, the draw ---"
# One line per draw, and it is the KERNEL's line: the plugin's verdict is
# derived from these numbers, so counting the plugin's line alone would be
# counting an interpretation rather than a measurement.
printf '      draws submitted: %s\n' "$(grep -ac 'OP2 KMD: draw id' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
# The whole claim on one line, the way b499's fill verdict had to be: four
# fences landed, the box is non-empty, and NOTHING changed outside it.
printf '      draws that landed: %s\n' "$(grep -ac -- 'fences 4/4 changed [1-9]' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      draws outside 0:  %s\n' "$(grep -ac -- 'outside 0 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      draws outside 1:  %s\n' "$(grep -ac -- 'outside 1 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin verdict:   %s\n' "$(grep -ac 'F4b: the 3D pipe wrote' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin NO VERDICT: %s\n' "$(grep -ac 'F4b: NO VERDICT' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      draw refusals:    %s\n' "$(grep -ac 'OP2 GPU8916 F4b: ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      stream overrun:   %s\n' "$(grep -ac 'F4b: stream is' "/tmp/${TAG}-live.log" 2>/dev/null || true)"

echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
