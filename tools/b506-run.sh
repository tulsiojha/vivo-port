#!/bin/bash
#
# b506: RUNG F4b-1 -- IS IT THE DRAW, OR IS IT THE PLUGIN'S CONTEXT?
#
# b505 ANSWERED ITS QUESTION ON THE FIRST BOOT, 41 submissions out of 41:
#
#   control: tail wait=0 zpass=0 flush=0 have 0xdeadbeef 0xdeadbeef 0xdeadbeef
#            -- parked at CP_WAIT_FOR_IDLE: the PIPE never went idle
#   rbbm 0xc0084003 busy HI,CP_ME,CP_NRT,PC_DCALL,GPU_NOHC,GPU
#
# w=144 on all 41, so the probe took; 0 parked at ZPASS, 0 at FLUSH, 0 retired.
# So the CP walks past CP_DRAW_INDX and parks at CP_WAIT_FOR_IDLE because the
# 3D pipe never goes idle, and ZPASS_DONE / CACHE_FLUSH are downstream and were
# never the problem. b504's premise is dead twice over.
#
# The RBBM value is the new information. Decoded with mesa 25.0.7's a3xx.xml
# (this driver's old masks were mislabelled -- bit 0 "ALWAYS_ON" is HI_BUSY,
# and "ahb" is PC_DCALL), the set is:
#
#   HI, CP_ME, CP_NRT, PC_DCALL, GPU_NOHC, GPU      <- set
#   RB, SP, VSC, HLSQ, TSE, VFD, VPC                <- CLEAR
#
# A draw call that never retired, with NOTHING downstream even started. PC is
# stuck before it dispatches, not mid-rasterisation.
#
# THE ONE VARIABLE LEFT IS CONTEXT, NOT STREAM. Every draw that hangs runs from
# inside the plugin, after MTLIOAccelDevice is registered. Every draw that was
# ever measured PRODUCING FRAGMENTS (b380's ladder: 1,097,728 samples for 1,024
# points) ran from stateProbe() at boot with no plugin in the process. Both go
# through the same stream builder, so the state group is identical -- which
# leaves where and when it runs.
#
# THIS BOOT RUNS THE SAME DRAW IN BOTH CONTEXTS, ONE BOOT:
#
#   F4b BOOT: BEFORE THE PLUGIN ... flush=1    then the plugin's flush=0
#       -> the plugin's registration changed the GPU's state. That is the
#          thing to re-establish before drawing, and it is a finding about
#          the plugin, not about the draw.
#   both flush=0
#       -> the plugin is innocent; the difference is elsewhere and the next
#          suspect is what else stateProbe() used to leave programmed.
#
# The boot probe draws into the driver's own 16 KB page, the same one the
# control uses, because at boot there is no surface to name.
#
# What this costs: if the draw wedges the pipe at boot, everything after it in
# this boot is dead -- no fills, no plugin verdict, SpringBoard crash-loops.
# The ladder line prints BEFORE that, so the answer survives the cost. Expect
# `plugin loaded` to be low and `homescreen` 0 if the boot draw hangs.
#
# The plugin is unchanged this round, so the rootfs does not need flashing:
# SKIP_ROOTFS=1 is valid because b505's full flash completed (92 OKAY).
#
# Usage: tools/b506-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b506}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b506-b1.img"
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
SHOW='OP2 METAL:\|OP2 AGX:\|newUserClient requested\|OP2 FB: metal\|MetalPlugin\|metal disabled\|SIGDELIV\|PROC_EXIT\|USER_BREAKPOINT\|CFRelease\|now showing\|booted to homescreen\|panic\|Panic\|cannot have null\|assertion failed\|OP2 METAL: FUNCTION\|OP2 METAL:   DRAW\|vertex bytes\|index bytes\|setViewport\|buffer len=\|phys id \|surface=%p id=\|scanout \|OP2 KMD: fill \|fills, \|OP2 KMD: draw \|OP2 GPU8916 F4b:\|F4b: the 3D pipe\|F4b: NO VERDICT\|F4b: tail\|OP2 METAL: F4b:\|OP2 GPU8916 C2\|ring PROGRAMMED\|not in bypass\|ring is not up\|refusing the submit\|context banks on demand\|CB0 gfx3d\|CB1 gfx3d\|did not catch up\|ring full (need\|stream is %u dwords\|fences %u/4, want\|parked at \|tail wait='

preflight() {
    local img="$1" bad=0 dump=/tmp/b506-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- the accelerator would still"
        echo "   name AGXMetalA8 and our bundle would never be looked at."
        bad=1
    fi
    if ! grep -q "op2_gpu=65 " "$dump"; then
        echo "!! $img does not carry op2_gpu=65 -- the ring is not requested."
        bad=1
    fi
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
            echo "   build did not take; check out/b506-build.log."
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
    # b506's deliverables. Every one is a KERNEL string; the plugin's own lines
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
             "F4b BOOT: the pages a draw needs are not there"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b506 string \"$t\" -- this is b503"
            echo "   again, with the ladder absent. Do NOT flash it."
            bad=1
        fi
    done
    return $bad
}

echo "=== b506: rung F4b-1 -- which tail packet holds the draw ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: metal=2, op2_gpu=65, ordered trace, OP2 METAL relay,"
echo "               F3 surface line, control, tail ladder, RBBM fields"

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
        echo "!! out/ios12-root.hfs does not contain the b506 bundle"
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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b506-system.log; then
        echo "!! system flash failed -- OP2Metal.bundle would not be on the"
        echo "   device, so this boot could not answer its question."
        exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b506, live capture ${LIVE_SECS}s ==="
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

echo "      --- b506: the boot draw, before the plugin ---"
printf '      boot probe ran:   %s\n' "$(grep -ac 'F4b BOOT: BEFORE THE PLUGIN' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      boot no pages:    %s\n' "$(grep -ac 'F4b BOOT: the pages' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      boot flush=1:     %s\n' "$(grep -ac 'F4b BOOT: BEFORE THE PLUGIN.*flush=1 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      boot wait=0:      %s\n' "$(grep -ac 'F4b BOOT: BEFORE THE PLUGIN.*tail wait=0 ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      boot changed>0:   %s\n' "$(grep -ac 'F4b BOOT: BEFORE THE PLUGIN.*changed [1-9]' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin flush=1:   %s\n' "$(grep -ac 'F4b: tail wait 1 zpass 1 flush 1' "/tmp/${TAG}-live.log" 2>/dev/null || true)"

echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
