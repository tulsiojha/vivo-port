#!/bin/bash
#
# b526: PAD TO AN EVEN LENGTH -- THE PARITY FIX
#
# WHAT b525 MEASURED (docs/11 7.32)
#
#   The ring's pad was `pad` ZERO dwords, and a zero dword is not a skip:
#   cp_type3_packet stores `cnt - 1`, so a zero is a TYPE-0 header with ONE
#   payload dword -- two dwords. Consecutive zeros pair up, and an ODD pad
#   leaves a header in the ring's last dword whose payload is ring[0]: the CP
#   eats the first dword of the next stream and decodes every packet after it
#   one dword late. b525 saw exactly that, having predicted the parity first:
#
#     b525 WRAP draw 40 (control): at 15375 pad 1009 odd 1 hdr 0x00000000
#         rptr 0 -> wptr 0 start 0
#         -> control fences 0/4   first 0xcdcdcdcd
#     parked at CP_WAIT_FOR_IDLE: the PIPE never went idle
#
#   pad = 16384 - wptr, so an odd pad is exactly an odd wptr. b525 had ONE
#   wrap in the boot, so it could not separate "an odd pad desyncs" from "any
#   wrap kills the pipe". This boot separates them.
#
# THIS BOOT DIFFERS FROM b525 IN EXACTLY ONE THING
#
#   The pad's CONTENT. An even number of zeros, and when the pad length is odd
#   a self-contained ONE-DWORD NOP in the ring's last dword:
#
#     zpad = pad & ~1;  zeros for zpad;  if (zpad < pad) ring[4095] = NOP
#
#   Nothing else changes: same calls, same order, same ring size, same plugin,
#   same cmdline, same instrumentation.
#
# WHY THIS IS A CONTROLLED COMPARISON AND NOT A COIN FLIP
#
#   The pad LENGTH is unchanged -- 1009, still odd -- because it is derived
#   from WPTR, and WPTR reaches 15375 in this boot for the same reason it did
#   in b525. Only the last dword differs: a zero in b525, a 1-dword NOP here.
#   So a wrap that survives is the CONTENT doing the work, not a luckier
#   parity. That is the whole reason this is one boot and not a sweep.
#
#   The NOP is 0xc0001000 (type-3, CP_NOP, total count 1). The wrap line prints
#   the ring's last dword, so the fix is visible in the log rather than
#   inferred from the source:
#
#     last 0xc0001000   the fix is in this image and it wrote the NOP
#     last 0x00000000   the fix did NOT take -- the pad is still all zeros
#
# WHAT EACH ANSWER MEANS
#
#   last 0xc0001000, that wrap's control 4/4, more than one wrap, no "parked"
#       -> CONFIRMED, and separated. The parity was the cause: an odd-length
#          pad desynced the CP and the 3D pipe was the victim. The ring now
#          cycles, and the pipe survives past draw 40 for the first time.
#   last 0xc0001000 but still 0/4 and parked
#       -> REFUTED. The pad content is not the cause; the wrap itself is, and
#          the next boot asks what the CP does at the boundary (RPTR before and
#          after the pad is consumed, with the pad's dwords printed).
#   last 0x00000000
#       -> the build did not take the fix. Nothing else in the boot means
#          anything; rebuild before reading it.
#   zero wraps
#       -> the boot never reached 15375, so nothing was tested. Say so.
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

TAG="${1:-b526}"
LIVE_SECS="${2:-420}"
RECOVERY="out/recovery-b1.img"
IMG="out/b526-b1.img"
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

SHOW='b526 WRAP draw\|parked at CP_WAIT_FOR_IDLE\|NO SURFACE VERDICT\|ring full\|did not catch up\|OP2 METAL: F4b-2a: arm 0 \|OP2 KMD: F4b-2a fs\|OP2 FB: b512\|OP2 FB: msm8916 scanout\|booted to homescreen\|panic\|Panic\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b526-preflight.strings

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

    # THIS ROUND'S DELIVERABLES, all KERNEL strings. "b526 WRAP draw" carries
    # the new `zpad`/`last` fields, so it doubles as the marker that this build
    # is b526 and not b525. "b524 surface" must survive: a build that lost the
    # sentinel guard would bring the panic back with nothing in the log saying
    # so.
    for t in "b526 WRAP draw" \
             "b526 ring draw" \
             "last 0x%08x rptr %u" \
             "b524 surface" \
             "ARM where %u prog %u" \
             "ca_uber_fragment_lp0_cp0_fo2"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b526 string \"$t\" -- the kernel build"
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

echo "=== b526: pad to an even length, NOP in the ring's last dword ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b526 wrap+ring strings,"
echo "               b524's guard, F4b-2a names"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# b526 DOES NOT CHANGE THE PLUGIN, so the bundle already on the device is the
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
echo "    rootfs: bundle present (b526 does not change it) -- system flash will be SKIPPED"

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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b526-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b526, live capture ${LIVE_SECS}s ==="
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

echo "    --- every wrap, with the pad, its parity, and the ring's last dword ---"
if grep -aq 'b526 WRAP draw' "$L" 2>/dev/null; then
    grep -a 'b526 WRAP draw' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -8
else
    echo "    NONE -- the boot never reached a wrap, so nothing was tested"
fi

echo
echo "    --- THE PAIRING: each wrap and the control draw it preceded ---"
echo "    (the wrap line is printed right after the append, so the next"
echo "     'control into the driver' line is that same draw's outcome)"
awk '
    /b526 WRAP draw/ { pending = $0; has = 1; next }
    /control into the driver/ && has {
        pad = "-"; odd = "-"; at = "-"; last = "-"; zp = "-"
        nw = split(pending, wf, " ")
        for (i = 1; i <= nw; i++) {
            if (wf[i] == "pad")  pad = wf[i+1]
            if (wf[i] == "odd")  odd = wf[i+1]
            if (wf[i] == "at")   at  = wf[i+1]
            if (wf[i] == "zpad") zp  = wf[i+1]
            if (wf[i] == "last") last = wf[i+1]
        }
        fe = "-"; first = "-"
        for (i = 1; i <= NF; i++) {
            if ($i == "fences") { split($(i+1), q, "/"); fe = q[1] "/" q[2] }
            if ($i == "first")  first = $(i+1)
        }
        printf "      wrap at %-6s pad %-5s odd %-2s zpad %-5s last %-11s -> control fences %-4s first %s\n", at, pad, odd, zp, last, fe, first
        has = 0
    }
' "$L" 2>/dev/null

echo
echo "    --- where the pipe stopped, in the driver's words ---"
if grep -aq 'parked at CP_WAIT_FOR_IDLE' "$L" 2>/dev/null; then
    grep -a 'parked at CP_WAIT_FOR_IDLE' "$L" 2>/dev/null | tr -d '\r' \
        | sed 's/^/    /' | head -2
else
    echo "    none -- the pipe did not park at idle anywhere in this boot"
fi
grep -a 'ring full\|did not catch up' "$L" 2>/dev/null | tr -d '\r' \
    | sed 's/^/    /' | head -3

echo
echo "    --- the display path, unchanged ---"
grep -a 'b512 CTL_FLUSH\|msm8916 scanout ON' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -3

echo
echo "    --- everything else ---"
grep -a "$SHOW" "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -10

echo "    --- verdict ---"
printf '      panic lines:          %s   (MUST be 0)\n' \
    "$(grep -ac 'OP2 PANIC\|Kernel data abort' "$L" 2>/dev/null || true)"
printf '      wraps taken:          %s   (b525 took 1 and died on it)\n' \
    "$(grep -ac 'b526 WRAP draw' "$L" 2>/dev/null || true)"
printf '      ... with last=NOP:    %s   (0xc0001000 -- the fix wrote it)\n' \
    "$(grep -ac 'b526 WRAP draw.* last 0xc0001000 ' "$L" 2>/dev/null || true)"
printf '      ... with last=zero:   %s   (must be 0: the pad is no longer all zeros)\n' \
    "$(grep -ac 'b526 WRAP draw.* last 0x00000000 ' "$L" 2>/dev/null || true)"
printf '      parked at idle:       %s   (b525: 2.  Must be 0 if the parity was it)\n' \
    "$(grep -ac 'parked at CP_WAIT_FOR_IDLE' "$L" 2>/dev/null || true)"
printf '      NO SURFACE VERDICT:   %s   (b525: 2)\n' \
    "$(grep -ac 'NO SURFACE VERDICT' "$L" 2>/dev/null || true)"
printf '      ring full:            %s   (b525: 990.  Must be 0 for a live ring)\n' \
    "$(grep -ac 'ring full' "$L" 2>/dev/null || true)"
printf '      control draws:        %s   (b525: 25 good.  More means it went past 40)\n' \
    "$(grep -ac 'control into the driver' "$L" 2>/dev/null || true)"
printf '      ... of those 4/4:     %s\n' \
    "$(grep -ac 'control into the driver.*fences 4/4' "$L" 2>/dev/null || true)"
echo
echo "    THE QUESTION, AND IT IS ONE: does the pad's CONTENT decide it?"
echo
echo "      the pad length is unchanged from b525 -- 1009, still odd -- because"
echo "      it is derived from WPTR. Only the last dword differs. So:"
echo
echo "      last 0xc0001000, wrap control 4/4, no 'parked'"
echo "        -> CONFIRMED and SEPARATED. The odd-length pad was desyncing the"
echo "           CP; the pipe was the victim. The ring cycles now, and the pipe"
echo "           survives past draw 40 for the first time."
echo "      last 0xc0001000, still 0/4 and parked"
echo "        -> REFUTED. The wrap itself is the cause, not the pad's content."
echo "           Next boot prints the pad's dwords and RPTR either side of it."
echo "      last 0x00000000"
echo "        -> the fix is not in this image. Nothing else means anything."
echo
echo "    (screen: flash b526, bands OFF, LIVE ${LIVE_SECS}s)"
