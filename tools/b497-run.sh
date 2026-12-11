#!/bin/bash
#
# b497: RUNG F4a, SECOND ATTEMPT -- THE RING STANDS ON ITS OWN.
#
# b496 asked the same question and got `ok 0 fences 0/4 words 0/2048 phys 0x0`
# with the plugin reporting `kr 0xe00002bc`. The log had
#
#     OP2 GPU8916: op2_gpu=0x41 (probe=1 ... ring=1 ...)
#     OP2 GPU8916: stage B complete
#
# and NO C2 line at all. Three defects, all in the kernel, none in the fill:
#
#  1. THE GUARD HAD NO else. RING was nested inside `if (fFlags & TZ)`, so
#     `op2_gpu=0x41` -- ring without TZ -- never called ringStart() and never
#     printed a reason. The log said `ring=1` for a ring that never ran.
#
#  2. THE PRECONDITION WAS UNOBTAINABLE. ringStart() refused unless
#     `gOP2TZ.cbRan`, which only the TZ probe sets. So even if it had been
#     called it would have refused -- and the only way to satisfy it was to
#     pass three more flags (+8 TZ, +16 SEC, +32 CB) that have nothing to do
#     with wanting a ring. A precondition that is a MEASUREMENT must be
#     obtainable by whoever needs it: ensureBypass() now runs the SMMU
#     context-bank read on demand (probe_tz + restore_sec_cfg + the SMMU's
#     own clocks, without which the read resets the SoC -- b283).
#
#  3. `gOP2C2.ran` WAS SET BEFORE THE RING EXISTED. It was ringStart()'s first
#     statement, before the precondition and before IOMallocContiguous, so
#     `ringUp=1` and fillSurface()'s gate both read true for a ring that did
#     not exist. That is not a misleading number, it is a latent kernel NULL
#     write into fRingVirt. `ran` is now set at the one point where it is
#     true: after RB_BASE/RB_CNTL/WPTR name the ring.
#
# What this boot therefore tests, in one sentence: the ring starts from
# `op2_gpu=65` alone, and the fill that b496 could not submit now reaches the
# CP and lands in surface id 2.
#
# What success looks like
#   OP2 GPU8916 C2: measuring the context banks on demand   (ensureBypass ran)
#   OP2 GPU8916: CB0 gfx3d_user SCTLR=0x00000000 M=0        (bypass, measured)
#   OP2 GPU8916 C2: ring PROGRAMMED (0x...) - a submit is safe from here
#   OP2 KMD: fill id 2 off 0 words 2048/2048 pat 0xff0000ff
#            -> ok 1 fences 4/4 wrong 0 first 0xff0000ff phys 0x...
#   OP2 METAL: F4: 8/8 fills, 32 fences, 0 wrong of 16384 dwords
#
# What failure looks like, and each line now names its own cause
#   no "OP2 KMD: fill" line   the plugin never committed (check OP2 METAL)
#   "refusing the submit"     the ring could not be started -- the reason is
#                             printed immediately above it
#   "not in bypass"           a context bank translates; the phys addresses in
#                             this driver would be read as iovas. That is the
#                             page-table job, not the fill's
#   fences 0/4                the CP fetched nothing, or the ME is halted
#   wrong > 0                 the write landed elsewhere or the read-back was
#                             stale -- the phys is printed on the same line
#
# Usage: tools/b497-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b497}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b497-b1.img"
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
SHOW='OP2 METAL:\|OP2 AGX:\|newUserClient requested\|OP2 FB: metal\|MetalPlugin\|metal disabled\|SIGDELIV\|PROC_EXIT\|USER_BREAKPOINT\|CFRelease\|now showing\|booted to homescreen\|panic\|Panic\|cannot have null\|assertion failed\|OP2 METAL: FUNCTION\|OP2 METAL:   DRAW\|vertex bytes\|index bytes\|setViewport\|buffer len=\|phys id \|surface=%p id=\|scanout \|OP2 KMD: fill \|fills, \|OP2 GPU8916 C2\|ring PROGRAMMED\|not in bypass\|ring is not up\|refusing the submit\|context banks on demand\|CB0 gfx3d\|CB1 gfx3d'

preflight() {
    local img="$1" bad=0 dump=/tmp/b497-preflight.strings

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
    # b497's three deliverables. Without these the image is b496 again and the
    # boot would answer last round's question. mkimages repackages whatever
    # kernel is on disk, so a FAILED build would be flashed silently.
    for t in "ring PROGRAMMED" "measuring the context banks on demand" \
             "ring is not up and cannot be"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b497 string \"$t\" -- the kernel"
            echo "   build did not take; check build-msm8916.log."
            bad=1
        fi
    done
    return $bad
}

echo "=== b497: rung F4a -- the ring stands on its own, and the fill lands ==="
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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b497-system.log; then
        echo "!! system flash failed -- OP2Metal.bundle would not be on the"
        echo "   device, so this boot could not answer its question."
        exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b497, live capture ${LIVE_SECS}s ==="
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

echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
