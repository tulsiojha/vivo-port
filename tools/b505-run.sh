#!/bin/bash
#
# b505: RUNG F4b-1 -- WHICH PACKET HOLDS THE DRAW.
#
# b504 WAS A NULL RESULT, and the reason is in its own log. It passed drain=0 to
# drop CP_WAIT_FOR_IDLE and reported `fences 3/4` as "the CP is blocked at
# ZPASS_DONE". It is not: `drain == 0` returns from the stream builder AT F2 --
# before the wait, the ZPASS_DONE event, the cache flush AND F3. The whole tail
# left the stream:
#
#     b503 (drain=1)   start=6245 w=138
#     b504 (drain=0)   start=6245 w=127     <- 11 dwords, exactly the tail
#
# 11 = WAIT(2) + ZPASS_DONE(2) + type-0 separator(2) + CACHE_FLUSH(2) + F3(3).
# And the fourth fence dword was still the prefill, which b504 printed beside
# the count without reading it:
#
#     have 0x50000020 0x50000021 0x50000022 0xdeadbeef (prefill 0xdeadbeef)
#
# So `fences 3/4` counted a fence that was never emitted. Nothing hung. The CP
# was never asked to drain, and b504 said nothing about either packet.
#
# THE FIX IS TO MOVE THE MEASUREMENT, NOT TO DELETE THE WORK. Three waiting
# packets sit between F2 and F3, in this order:
#
#     CP_WAIT_FOR_IDLE             the pipe must go idle
#     CP_EVENT_WRITE(ZPASS_DONE)   the Z pass counter must reach its target
#     CP_EVENT_WRITE(CACHE_FLUSH)  the cache must be flushed
#
# b505 puts a fence after the first and after the second, so one boot reads the
# CP's position directly. Nothing is removed from the stream; the tail is the
# full 138 dwords plus two 3-dword fences, so w=144.
#
#     tail wait 0                    parked at CP_WAIT_FOR_IDLE -- the PIPE
#                                    never went idle, so the DRAW holds it
#     tail wait 1 zpass 0            the pipe went idle and the Z pass counter
#                                    never arrived
#     tail wait 1 zpass 1 flush 0    both retired, so it is CACHE_FLUSH
#     tail flush 1                   the draw retired
#
# The drain is back on (b504's change is withdrawn, not built upon) because the
# ladder needs the tail to exist.
#
# What success looks like
#   OP2 GPU8916 F4b: control: tail wait=1 zpass=1 flush=0 have ... want ...
#                    -- parked at CACHE_FLUSH
#                                 the pipe and the counters are both fine and
#                                 the blocker is the flush -- which does not wait
#                                 on the pipe at all, so the next question is
#                                 why an event packet with nothing to wait for
#                                 never retires
#   ... tail wait=0 ...          the draw hangs the pipe. F4b-1's original
#                                hypothesis, now measured instead of assumed
#   ... tail wait=1 zpass=0 ...  a counter that never arrives; ZPASS_DONE needs
#                                RB_SAMPLE_COUNT_ADDR to be a real address
#   ... flush=1 ...              the draw retired; then `changed N/4096`
#
# What failure looks like
#   "w=144" absent, or "stream is N dwords but was sized"   the probe did not
#                                 take and this is b503 again
#   "no fence detail"            the ladder never printed
#   "tail wait 0" with `changed > 0`   contradictory -- report it, do not
#                                 explain it away
#
# Also new this boot: the RBBM line prints FIELDS, not the raw dword. b504 logged
# `rbbm 0xc0080001` and it was read as "the pipe reports itself busy", which was
# wrong -- blockbusy is bits 1..15 and that value has none of them set. Its bits
# are 0 (ALWAYS_ON), 19 (the AHB field) and 30/31 (undecoded). Decoding a
# register by hand is reading it wrong; the fields are printed now.
#
# Usage: tools/b505-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b505}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b505-b1.img"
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
    local img="$1" bad=0 dump=/tmp/b505-preflight.strings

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
            echo "   build did not take; check out/b505-build.log."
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
    # b505's deliverables. Every one is a KERNEL string; the plugin's own lines
    # are checked against out/ios12-root.hfs below. Putting a plugin string in
    # this list is how a preflight reports MISSING for a string that is merely
    # in the other binary.
    for t in "tail wait=%u zpass=%u flush=%u" \
             "parked at CP_WAIT_FOR_IDLE: the PIPE never went idle" \
             "parked at ZPASS_DONE: the pipe went idle" \
             "parked at CACHE_FLUSH" \
             "fences %u/4 rbbm 0x%08x busy %s" \
             "OP2 KMD: draw tail wait %u zpass %u flush %u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b505 string \"$t\" -- this is b503"
            echo "   again, with the ladder absent. Do NOT flash it."
            bad=1
        fi
    done
    return $bad
}

echo "=== b505: rung F4b-1 -- which tail packet holds the draw ==="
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
        echo "!! out/ios12-root.hfs does not contain the b505 bundle"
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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b505-system.log; then
        echo "!! system flash failed -- OP2Metal.bundle would not be on the"
        echo "   device, so this boot could not answer its question."
        exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b505, live capture ${LIVE_SECS}s ==="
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

echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
