#!/bin/bash
#
# b499: RUNG F4a, FOURTH ATTEMPT -- THE INDEX FIX, 8 x 256 WORDS.
#
# b497 CLOSED F4a in substance: the CP wrote 2048 dwords of 0xff0000ff into
# surface id 2, the kernel read every one back (`wrong 0 first 0xff0000ff`), and
# the panel showed a blue horizontal line at the top of an otherwise black
# screen. That was the first GPU-produced pixel in this port.
#
# b497 also showed only ONE of eight chunks landing, and b498 proved that was
# not (mainly) a timeout. It was an INDEX bug in fillSurface():
#
#     w = op2_c3_fence(ring, start + w, ...)      // w was RELATIVE
#
# op2_c3_fence(ring, w, ...) takes an index into `ring` and returns the next
# index, so after the first call `w` held an ABSOLUTE index and the second call
# added `start` again. With start == 0 that is correct by accident -- which is
# exactly why chunk 0 landed and nothing else. With start == 6156 the third
# fence was written at 6156 + 18459 = 24615, i.e. 32 KB past the end of a 64 KB
# ring, and the published WPTR became 30777 on a 16384-dword ring. b498 read
# back `RPTR=27008 WPTR=37061`, refused every later append as ring-full, and
# SpringBoard crash-looped: 30 plugin loads, 113 traps, every fill after the
# first `ok 0`.
#
# So b498's throughput fix (drain + a fence wait proportional to `words`) was
# necessary but not sufficient, and the 64 KB version of the fill made the
# index bug reach further. This boot changes both things at once:
#
#   kernel  ONE ABSOLUTE CURSOR (`at`) from the first packet to the WPTR
#           publish, plus a self-check: if `at - start != need` the stream is
#           NOT submitted and the mismatch is logged. A packet-length bug then
#           says so instead of corrupting the ring.
#   kernel  on `fences < 4`, print the four dwords actually read, with the
#           prefill value for comparison -- "never written" and "written with
#           the wrong value" were indistinguishable before.
#   plugin  8 x 256 words instead of 8 x 2048. The question is "does every
#           chunk land, including the seven that do not start at 0", which
#           needs start != 0, not a big total. 2048 words total is ~0.5 s of CP
#           time and 6240 ring dwords -- it exercises the non-zero start seven
#           times and never wraps.
#
# What success looks like
#   OP2 GPU8916 C2: ring PROGRAMMED ...
#   8 x  OP2 KMD: fill id 2 off <n> words 256/256 pat 0xff0000ff
#            -> ok 1 fences 4/4 wrong 0 first 0xff0000ff phys 0x...
#   OP2 METAL: F4: 8/8 fills, 32 fences, 0 wrong of 2048 dwords
#   a blue hairline at the top of the screen, as in b497 -- the same 8 KB, now
#   written by eight submissions instead of one
#
# What failure looks like, and each line names its own cause
#   "stream is N dwords but was sized M"  the cursor check caught a length bug
#                                         before it touched the ring
#   "fences N/4, want ... have ..."       the four dwords are printed; 0xdeadbeef
#                                         means never written, the right value
#                                         means the COUNT was wrong
#   "ring full (need 780 dwords"          should be impossible: 8 x 780 = 6240
#                                         of 16384. If it appears, the drain
#                                         never freed the ring
#   fewer than 8 fill lines               the commit stopped early -- check for
#                                         a PROC_EXIT on SpringBoard
#   more than 8 fill lines                the process restarted, so a fresh
#                                         gFillTried fired again: count
#                                         "plugin loaded" before believing it
#
# Usage: tools/b499-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b499}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b499-b1.img"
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
SHOW='OP2 METAL:\|OP2 AGX:\|newUserClient requested\|OP2 FB: metal\|MetalPlugin\|metal disabled\|SIGDELIV\|PROC_EXIT\|USER_BREAKPOINT\|CFRelease\|now showing\|booted to homescreen\|panic\|Panic\|cannot have null\|assertion failed\|OP2 METAL: FUNCTION\|OP2 METAL:   DRAW\|vertex bytes\|index bytes\|setViewport\|buffer len=\|phys id \|surface=%p id=\|scanout \|OP2 KMD: fill \|fills, \|OP2 GPU8916 C2\|ring PROGRAMMED\|not in bypass\|ring is not up\|refusing the submit\|context banks on demand\|CB0 gfx3d\|CB1 gfx3d\|did not catch up\|ring full (need\|stream is %u dwords\|fences %u/4, want'

preflight() {
    local img="$1" bad=0 dump=/tmp/b499-preflight.strings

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
    return $bad
}

echo "=== b499: rung F4a -- the index fix, eight chunks of 256 ==="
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
for s in "F4: %u/%u fills" "commitAndWaitUntilSubmitted" "surface=%p id=%u" "FUNCTION %s"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b496 bundle"
        echo "   (no \"$s\"). Run tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: bundle present (F4 submit hook), unmounted"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "${SKIP_ROOTFS:-0}" != "1" ]]; then
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b499-system.log; then
        echo "!! system flash failed -- OP2Metal.bundle would not be on the"
        echo "   device, so this boot could not answer its question."
        exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b499, live capture ${LIVE_SECS}s ==="
if ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
fi
FLASHED=1
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi

echo "    --- the ring and the fill ---"
grep -a 'OP2 GPU8916 C2\|ring PROGRAMMED\|context banks\|CB[01] gfx3d\|not in bypass\|ring is not up\|OP2 KMD: fill\|OP2 METAL: F4:' \
    "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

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

echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
