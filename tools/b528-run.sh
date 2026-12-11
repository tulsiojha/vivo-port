#!/bin/bash
#
# b528: WHO PUSHES WPTR PAST THE END OF THE RING
#
# WHAT b527 LEFT BEHIND (docs/11 7.34)
#
#   b527 removed `CP_ME_CNTL = 0` from the wrap and put five RBBM snapshots
#   inside it. The boot took ZERO wraps, so none of that ran: a null result,
#   and the removal is untested rather than refuted. What it did show:
#
#     init reset the ring              C2: ... rptr=5 wptr=5
#     the C3 sweep retired its fence   ring[19..136] fences 8/8, rptr=136
#     then RPTR froze at 176 and WPTR climbed to 74244 -- with no wrap taken
#
#   74244 on a 16384-dword ring. The CP can never consume it, and
#   op2_c3_ring_wrap declines for `wptr >= CP_DWORDS`, so from that moment
#   every append says "ring full" and the boot is over.
#
# THE GAP THIS BOOT CLOSES
#
#   op2_gpu_ring_append REFUSES an append that does not fit and does NOT touch
#   the pointer, so it cannot be the author of 74244. One of the eight callers
#   that write CP_RB_WPTR is. Until now not one of them was on the record, so
#   the log could say the ring died but never who killed it.
#
#   b528 routes all eight through op2_ring_publish(), which prints the label,
#   the value it is about to write, and RPTR. Three instruments, all upstream
#   of every early return, which is the whole point after b527:
#
#     b528 PUBLISH <who> w <n> rptr <n> ring 16384 [OUT-OF-RANGE]
#         first 24 unconditionally, then only out-of-range ones. The label is
#         the publisher: sub-a/b/c, sysmem-a/b, timed, rect, ib.
#
#     b528 ENTER draw <n> (<what>) wptr <n> rptr <n> me <hex> rbbm <hex>
#         the ring's state at the TOP of the first 12 draws, before the
#         ring-full return that swallowed b527's every draw. Its counter
#         advances on entry, so it is a real denominator.
#
#     b528 WRAP DECLINED wptr <n> >= ring 16384, rptr <n> (refusal <n>)
#         the silent early-return in ring_wrap, first 4 only. A silent decline
#         is why "never wrapped" and "pushed past its own end" were the same
#         log in b527.
#
# WHAT EACH ANSWER MEANS
#
#   a PUBLISH line with OUT-OF-RANGE
#       -> that label is the killer, named. b529 fixes that one path -- the
#          append and the publish disagree about who owns the bound.
#   no PUBLISH is out of range, but ENTER already shows wptr 74244
#       -> the value predates every publish this boot: init wrote it, or the
#          register reads back something we did not write. b529 reads WPTR
#          immediately after init's own write and again at the first draw.
#   ENTER shows wptr small and sane, and the ring dies later
#       -> the death is in the stream, not the pointer, and the DECLINED line
#          says where the CP stopped consuming.
#   no b528 lines at all
#       -> the kernel did not take the build. Do not read the boot.
#
# KERNEL-ONLY, SO NO SYSTEM FLASH
#
#   SKIP_ROOTFS defaults to 1, legitimate because the full system flash
#   completed (40 OKAY, 183.6 s). The plugin bundle is unchanged this round.
#
# THE CMDLINE IS b520's, BYTE FOR BYTE (247 B)
#

set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b528}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b528-b1.img"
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

SHOW='b528 PUBLISH\|b528 ENTER draw\|b528 WRAP DECLINED\|b527 PIPE\|parked at CP_WAIT_FOR_IDLE\|NO SURFACE VERDICT\|ring full\|did not catch up\|OP2 METAL: F4b-2a: arm 0 \|OP2 KMD: F4b-2a fs\|OP2 FB: b512\|OP2 FB: msm8916 scanout\|booted to homescreen\|panic\|Panic\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b527-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    # metal=2 must stay: without it the accelerator names AGXMetalA8 and our
    # bundle is never looked at.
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

    # THIS ROUND'S DELIVERABLES. "no-me-write" is the one that matters: it is a
    # literal in the format string that sits where CP_ME_CNTL = 0 used to be,
    # so its presence is the only cheap proof this image carries the removal
    # and not b526's kernel.
    for t in "b528 PUBLISH %s w %u rptr %u" \
             "b528 ENTER draw %u" \
             "b528 WRAP DECLINED wptr %u" \
             "b524 surface" \
             "ARM where %u prog %u" \
             "ca_uber_fragment_lp0_cp0_fo2"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b527 string \"$t\" -- the kernel build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done
    # The wrap line and the ring line survive this round untouched; if either
    # vanished the log would lose the pairing the verdict depends on.
    for t in "b526 WRAP draw" "b526 ring draw"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img lost the instrumentation string \"$t\"."; bad=1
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

echo "=== b528: who pushes WPTR past the end of the ring ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b528 PUBLISH/ENTER/DECLINED"
echo "               strings, b524's guard, F4b-2a names"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# b528 DOES NOT CHANGE THE PLUGIN, so the bundle already on the device is the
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
echo "    rootfs: bundle present (b528 does not change it) -- system flash will be SKIPPED"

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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b528-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b528, live capture ${LIVE_SECS}s ==="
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

echo
echo "    --- the publishes, in order: who wrote WPTR, and what they wrote ---"
python3 - "$L" <<'PY'
import re, sys

PUB = re.compile(r"b528 PUBLISH (\S+) w (\d+) rptr (\d+) ring (\d+)( OUT-OF-RANGE)?")
ENT = re.compile(r"b528 ENTER draw (\d+) \((.*?)\) wptr (\d+) rptr (\d+) "
                 r"me (0x[0-9a-f]+) rbbm (0x[0-9a-f]+)")
DEC = re.compile(r"b528 WRAP DECLINED wptr (\d+) >= ring (\d+), rptr (\d+) "
                 r"\(refusal (\d+)\)")

pubs, ents, decs = [], [], []
with open(sys.argv[1], "r", errors="replace") as fh:
    for line in fh:
        line = line.rstrip("\r\n")
        m = PUB.search(line)
        if m:
            pubs.append((m.group(1), int(m.group(2)), int(m.group(3)),
                         int(m.group(4)), bool(m.group(5))))
            continue
        m = ENT.search(line)
        if m:
            ents.append((int(m.group(1)), m.group(2), int(m.group(3)),
                         int(m.group(4)), m.group(5), m.group(6)))
            continue
        m = DEC.search(line)
        if m:
            decs.append(tuple(int(x) for x in m.groups()))

if not pubs and not ents and not decs:
    print("      no b528 lines at all -- the kernel did not take the build,")
    print("      or the boot never reached the driver. Nothing to read.")
    raise SystemExit(0)

if pubs:
    print("      #  who        w        rptr     flag")
    for i, (who, w, rp, ring, bad) in enumerate(pubs, 1):
        print("      %-2d %-10s %-8d %-8d %s"
              % (i, who, w, rp, "OUT-OF-RANGE" if bad else ""))
else:
    print("      no PUBLISH line -- no caller reached a publish this boot")

if ents:
    print()
    print("      --- the ring as each draw found it (before any early return) ---")
    for n, what, wp, rp, me, rbbm in ents:
        print("      draw %-2d %-12s wptr %-7d rptr %-7d me %s rbbm %s"
              % (n, what[:12], wp, rp, me, rbbm))
else:
    print()
    print("      no ENTER line -- drawInto was never entered")

if decs:
    print()
    print("      --- the wrap's silent refusal, now with a voice ---")
    for w, ring, rp, n in decs:
        print("      refusal %d: wptr %d >= ring %d, rptr %d" % (n, w, ring, rp))

print()
print("      --- THE TURNING POINT ---")
bad = [p for p in pubs if p[4]]
if bad:
    who, w, rp, ring, _ = bad[0]
    print("      first publish past the ring: '%s' wrote w %d on a %d-dword ring"
          % (who, w, ring))
    print("      -> THAT path owns the bound it did not check. b529 fixes it.")
elif ents and ents[0][2] > 16384:
    print("      no publish was out of range, but the FIRST draw already found")
    print("      wptr %d. The value predates every publish this boot: init wrote"
          % ents[0][2])
    print("      it, or the register reads back something we never wrote.")
    print("      -> b529 reads WPTR right after init's own write, and at the")
    print("         first draw, to see which of the two it is.")
elif ents:
    print("      the ring was sane at the first draw (wptr %d) and no publish"
          % ents[0][2])
    print("      went out of range: the pointer is not the fault this time.")
    print("      -> the death is in the stream; read the DECLINED lines and the")
    print("         RPTR each ENTER shows to find where the CP stopped.")
else:
    print("      not enough lines to say.")
PY

echo
echo "    --- where the pipe stopped, in the driver's words ---"
grep -a 'parked at CP_WAIT_FOR_IDLE\|did not catch up' "$L" 2>/dev/null | tr -d '\r' \
    | sed 's/^/    /' | head -4

echo
echo "    --- the display path, unchanged ---"
grep -a 'b512 CTL_FLUSH\|msm8916 scanout ON' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -3

echo
echo "    --- everything else ---"
grep -a "$SHOW" "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -10

echo "    --- verdict ---"
printf '      panic lines:          %s   (MUST be 0)\n' \
    "$(grep -ac 'OP2 PANIC\|Kernel data abort' "$L" 2>/dev/null || true)"
printf '      PUBLISH lines:        %s   (24 max unless some are out of range)\n' \
    "$(grep -ac 'b528 PUBLISH' "$L" 2>/dev/null || true)"
printf '      ... OUT-OF-RANGE:     %s   (0 is good news for the pointer)\n' \
    "$(grep -ac 'b528 PUBLISH.*OUT-OF-RANGE' "$L" 2>/dev/null || true)"
printf '      ENTER lines:          %s   (12 max -- first 12 draws)\n' \
    "$(grep -ac 'b528 ENTER draw' "$L" 2>/dev/null || true)"
printf '      WRAP DECLINED:        %s   (4 max -- the silent branch, now heard)\n' \
    "$(grep -ac 'b528 WRAP DECLINED' "$L" 2>/dev/null || true)"
printf '      wraps taken:          %s   (b525/b526: 1 each; b527: 0)\n' \
    "$(grep -ac 'b527 PIPE at' "$L" 2>/dev/null || true)"
printf '      ring full:            %s   (b527: 512)\n' \
    "$(grep -ac 'ring full' "$L" 2>/dev/null || true)"
printf '      control draws:        %s   (b527: 0)\n' \
    "$(grep -ac 'control into the driver' "$L" 2>/dev/null || true)"
printf '      ... of those 4/4:     %s\n' \
    "$(grep -ac 'control into the driver.*fences 4/4' "$L" 2>/dev/null || true)"
echo
echo "    THE QUESTION, AND IT IS ONE: which publisher owns the bound it did not"
echo "    check?"
echo
echo "    (screen: flash b528, bands OFF, LIVE ${LIVE_SECS}s)"
