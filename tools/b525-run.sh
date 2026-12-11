#!/bin/bash
#
# b525: INSTRUMENT THE WRAP -- CHANGE NOTHING ELSE
#
# WHAT b524 LEFT OPEN (docs/11 7.31)
#
#   The sentinel overflow was the panic and is fixed: b524 took no panic and
#   produced the first complete live-pipe arm table (14/14 arms 4/4, arm 6 the
#   only value that moves, arm 13 retired and inert). Then the pipe died at
#   draw 24 -- the ONE stream in the boot that began at ring offset 0:
#
#     control ... RPTR=151 WPTR=151 start=0 w=151
#     control: fences 0/4 rbbm 0x80004001 busy HI,CP_NRT,GPU rptr 151 wptr 151
#     control: tail wait=0 zpass=0 flush=0 ... parked at CP_WAIT_FOR_IDLE:
#         the PIPE never went idle, so the draw is holding it
#
#   RPTR = WPTR = 151, so the CP fetched the whole stream. It then parked at
#   CP_WAIT_FOR_IDLE because the 3D pipe never idled. After that WPTR read
#   74244 where the driver wrote 302, RPTR froze at 176, and op2_c3_ring_wrap
#   declines to wrap for wptr >= A306_RB_CP_DWORDS -- so every later append
#   reported "ring full" and 138 arm lines read 0/0. Silence, not agreement.
#
#   And the boot could not say WHY: gOP2C3Wraps is printed by the fill path
#   only and op2_c3_ring_wrap logs nothing, so `start=0` was the only evidence.
#
# THE HYPOTHESIS THIS BOOT TESTS
#
#   Both pad variants are compiled out (A306_D4_TYPE2_PAD = 0,
#   A306_D4_NOP_PAD = 0), so op2_c3_ring_wrap writes `pad` ZERO dwords. A zero
#   dword is not a skip -- it decodes as a TYPE-0 packet, header then payload,
#   so consecutive zeros PAIR UP:
#
#     pad EVEN  the last packet's header is at wptr+pad-2, its payload at
#               4095, and the CP arrives at ring[0] on a packet boundary.
#     pad ODD   the last header is at 4095 and its payload is ring[0] --
#               the CP eats the first dword of the next stream, and every
#               packet after it is decoded one dword late.
#
#   pad = 16384 - wptr, so pad is odd exactly when wptr is odd. The prediction
#   is therefore sharp: **the fatal wrap has odd = 1.** An even pad refutes the
#   hypothesis and sends the search back to the draw itself.
#
# WHAT THIS BOOT CHANGES
#
#   Instrumentation only. `ensure_room`'s return was discarded; it is now read
#   and printed. Two log lines are added:
#
#     b525 ring draw N (what): wptr W rptr R need N pad P wrap W start S
#         the first 40 draws, so WPTR's progression is on the record and the
#         pre-wrap value is visible -- b524's log could not supply it, because
#         only the FAILING draws print start/w.
#     b525 WRAP draw N (what): at A pad P odd O hdr H rptr R -> wptr W start S
#         every wrap, with the pad length and its parity.
#
#   Same calls, same order, same arguments. No draw, no state, no ring
#   behaviour is different from b524.
#
# WHAT EACH ANSWER MEANS
#
#   odd 1 at the fatal wrap, and that draw's control 0/4
#       -> CONFIRMED. The pad desyncs the CP on an odd-length wrap, and the
#          pipe is a victim, not the cause. b526 pads to an even length and
#          the same instrumentation shows the draw retiring.
#   odd 0 at the fatal wrap, control 0/4
#       -> REFUTED. The pad is not the cause; the draw at offset 0 is, and the
#          next boot compares the same stream at offset 0 against the same
#          stream at a non-zero offset.
#   no wrap at all before the wedge
#       -> WPTR = 0 came from somewhere else, which is itself the finding.
#   no wedge at all
#       -> this image is not b524's kernel with instrumentation; say so.
#
# KERNEL-ONLY, SO NO SYSTEM FLASH
#
#   SKIP_ROOTFS defaults to 1, legitimate because the full system flash
#   completed (40 OKAY, 183.6 s). The plugin bundle is unchanged by this round
#   and is verified by string below.
#
# THE CMDLINE IS b520's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b525}"
LIVE_SECS="${2:-420}"
RECOVERY="out/recovery-b1.img"
IMG="out/b525-b1.img"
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

SHOW='b525 WRAP draw\|b525 ring draw\|parked at CP_WAIT_FOR_IDLE\|NO SURFACE VERDICT\|ring full\|did not catch up\|OP2 METAL: F4b-2a: arm 0 \|OP2 KMD: F4b-2a fs\|OP2 FB: b512\|OP2 FB: msm8916 scanout\|booted to homescreen\|panic\|Panic\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b525-preflight.strings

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
    # The bands must stay ABSENT: they paint over every composited frame.
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! $img carries op2fb_bands=1 -- the test bands would paint over"
        bad=1
    fi
    # cpus=2 is LOAD-BEARING, not a budget line: without it the kernel brings up
    # CPUs 2 and 3, and `arm_cpu_init(): cpu 3 online` is followed within the
    # same second by a hard reset with no panic and the serial cut mid-word.
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! $img does NOT carry cpus=2 -- CPUs 2 and 3 will come up and the"
        echo "   phone will boot-loop at ~6 s with no panic line to read."
        bad=1
    fi

    # The flags are not the variable this round, but a wrong bitmask silently
    # removes the GPU ladder and then the boot measures something else.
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
            bad=1
        fi
    fi

    # THIS ROUND'S DELIVERABLES, all KERNEL strings. "b525 WRAP draw" and
    # "b525 ring draw" are the instrumentation; "b524 surface" must survive,
    # because b525 is b524 plus logging and a build that lost the guard would
    # bring the panic back without anything in the log saying so.
    for t in "b525 WRAP draw" \
             "b525 ring draw" \
             "b524 surface" \
             "ARM where %u prog %u" \
             "F4b-2a fs \"%s\" prog %d where %u" \
             "ca_uber_fragment_lp0_cp0_fo2"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b525 string \"$t\" -- the kernel build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done

    for t in "b512 CTL_FLUSH=0x%08x (all blocks" \
             "msm8916 scanout ON %ux%u stride=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the display string \"$t\"."
            bad=1
        fi
    done
    return $bad
}

echo "=== b525: instrument the wrap, change nothing else ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b525 wrap+ring strings AND"
echo "               b524's guard present"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# b525 DOES NOT CHANGE THE PLUGIN, so the bundle already on the device is the
# right one. Legitimate ONLY because b520's full system flash completed
# (40 OKAY, 183.6 s); the bundle is still verified by string below.
SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo2"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b520 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: bundle present (b525 does not change it) -- system flash will be SKIPPED"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "$SKIP_ROOTFS" == "1" ]]; then
    echo "=== system partition: SKIPPED (kernel-only round; bundle verified above) ==="
else
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b525-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b525, live capture ${LIVE_SECS}s ==="
if ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
fi
FLASHED=1
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi
L="/tmp/${TAG}-live.log"

echo "    --- the ring's own accounting, draw by draw ---"
grep -a 'b525 ring draw' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -28

echo
echo "    --- every wrap, with its pad and parity ---"
if grep -aq 'b525 WRAP draw' "$L" 2>/dev/null; then
    grep -a 'b525 WRAP draw' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -6
else
    echo "    NONE -- no wrap was taken at all, which contradicts b524"
fi

echo
echo "    --- THE PAIRING: each wrap and the control draw it preceded ---"
echo "    (the wrap line is printed right after the append, so the next"
echo "     'control into the driver' line is that same draw's outcome)"
awk '
    /b525 WRAP draw/ { pending = $0; has = 1; next }
    /control into the driver/ && has {
        # the wrap fields come from the SAVED line, not from the control line
        pad = "-"; odd = "-"; at = "-"; st = "-"
        nw = split(pending, wf, " ")
        for (i = 1; i <= nw; i++) {
            if (wf[i] == "pad")  pad = wf[i+1]
            if (wf[i] == "odd")  odd = wf[i+1]
            if (wf[i] == "at")   at  = wf[i+1]
            if (wf[i] == "start") st = wf[i+1]
        }
        fe = "-"; first = "-"
        for (i = 1; i <= NF; i++) {
            if ($i == "fences") { split($(i+1), q, "/"); fe = q[1] "/" q[2] }
            if ($i == "first")  first = $(i+1)
        }
        printf "      wrap at %-6s pad %-5s odd %-2s -> control fences %-4s first %s\n", at, pad, odd, fe, first
        has = 0
    }
' "$L" 2>/dev/null

echo
echo "    --- where the pipe stopped, in the driver's words ---"
grep -a 'parked at CP_WAIT_FOR_IDLE' "$L" 2>/dev/null | tr -d '\r' \
    | sed 's/^/    /' | head -2
grep -a 'ring full\|did not catch up' "$L" 2>/dev/null | tr -d '\r' \
    | sed 's/^/    /' | head -3

echo
echo "    --- the display path, unchanged ---"
grep -a 'b512 CTL_FLUSH\|msm8916 scanout ON' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -3

echo
echo "    --- everything else ---"
grep -a "$SHOW" "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -10

echo "    --- verdict ---"
printf '      panic lines:          %s   (MUST be 0: b525 is b524 plus logging)\n' \
    "$(grep -ac 'OP2 PANIC\|Kernel data abort' "$L" 2>/dev/null || true)"
printf '      ring lines (40 max):  %s\n' \
    "$(grep -ac 'b525 ring draw' "$L" 2>/dev/null || true)"
printf '      wraps taken:          %s\n' \
    "$(grep -ac 'b525 WRAP draw' "$L" 2>/dev/null || true)"
printf '      ... of those ODD pad: %s   (the hypothesis says the fatal one is odd)\n' \
    "$(grep -ac 'b525 WRAP draw.* odd 1 ' "$L" 2>/dev/null || true)"
printf '      NO SURFACE VERDICT:   %s   (>=1 means the pipe died)\n' \
    "$(grep -ac 'NO SURFACE VERDICT' "$L" 2>/dev/null || true)"
printf '      ring full:            %s   (must be 0 for a clean sweep)\n' \
    "$(grep -ac 'ring full' "$L" 2>/dev/null || true)"
printf '      parked at idle:       %s\n' \
    "$(grep -ac 'parked at CP_WAIT_FOR_IDLE' "$L" 2>/dev/null || true)"
echo
echo "      the last ring line before it stopped -- this is WPTR at the wrap:"
grep -a 'b525 ring draw' "$L" 2>/dev/null | tr -d '\r' | tail -3 | sed 's/^/        /'
echo
echo "    THE QUESTION, AND IT IS ONE: is the pad odd at the fatal wrap?"
echo
echo "      ODD 1, and that draw's control 0/4"
echo "        -> CONFIRMED. The pad is an odd number of ZERO dwords, and a zero"
echo "           dword is a TYPE-0 header+payload pair, so the last header sits"
echo "           at 4095 and eats ring[0] as its payload. The CP is one dword"
echo "           late for the whole stream and the pipe is a victim, not the"
echo "           cause. b526 pads to an EVEN length."
echo "      ODD 0, control 0/4"
echo "        -> REFUTED. The pad is exonerated and the draw at offset 0 is the"
echo "           suspect; the next boot runs the same stream at a non-zero"
echo "           offset and compares."
echo
echo "    (screen: flash b525, bands OFF, LIVE ${LIVE_SECS}s)"
