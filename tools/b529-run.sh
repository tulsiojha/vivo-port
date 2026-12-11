#!/bin/bash
#
# b529: DO NOT WRAP INTO A PIPE THAT HAS NOT DRAINED
#
# WHAT b528 PROVED (docs/11 7.35)
#
#   b527's five snapshots finally fired, and they name the defect:
#
#     b527 PIPE at 15375 st0 80004001 st1 00000001 st2 80004001
#         st3 c000c001 st4 80000001   me 00000000 00000000 00000000
#
#   Bit 0 is ALWAYS_ON, not busy. So st0 = CP_NRT+GPU: the pipe is still
#   working when the wrap is ENTERED. st2 is read after op2_c3_wait_idle
#   returned -- and it still reads CP_NRT+GPU. wait_idle polls
#   CP_ME_CNTL.BUSY, which is the ME's bit; the ME walks the ring and can be
#   idle while the fixed-function pipe it fed is still running.
#
#   me is 0x00000000 at all three points, so the CP_ME_CNTL=0 write b527
#   removed was provably inert -- that removal is now tested, not just untested.
#
#   And b528's publish routing cleared the pointer: 24 publishes, ZERO
#   out-of-range, while the register later reads 74244. So no path of ours
#   wrote that value. The pointer was never the fault; the drain was.
#
# THE CHANGE, AND IT IS ONE
#
#   ring_wrap now calls op2_c3_wait_pipe_idle() after op2_c3_wait_idle(): poll
#   RBBM_STATUS until GPU_BUSY and CP_NRT_BUSY are both clear on three
#   consecutive reads, up to 100 ms. If it drains, wrap as before. If it does
#   not, DO NOT WRAP -- log it and let the append say "ring full" in its own
#   words, because a wrap that commits into a busy pipe poisons the ring for
#   the rest of the boot while a refusal is a log that can be read.
#
#   Three consecutive clear reads, not one: b528 saw st1 clear and st2 busy
#   with no submission between them, so the bits flap as the pipe finishes.
#
# WHAT EACH ANSWER MEANS
#
#   drained, and the draw after the wrap retires 4/4, and more wraps
#       -> CONFIRMED. The drain was the missing precondition, the ring cycles,
#          and the pipe survives the wrap for the first time since b524.
#   drained, but the draw after the wrap still retires 0/4
#       -> REFUTED. The pipe was quiet at the commit and the stream still
#          failed, so the fault is in what the wrap does to the ring's
#          contents, not to the pipe's timing.
#   STILL BUSY
#       -> the pipe never went quiet within 100 ms, so the previous draw is
#          genuinely stuck and the wrap was never safe. Read that draw.
#   no wrap at all
#       -> nothing was tested; say so.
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

TAG="${1:-b529}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b529-b1.img"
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

SHOW='b529 WRAP PIPE\|b527 PIPE\|b528 PUBLISH.*OUT-OF-RANGE\|b526 WRAP draw\|parked at CP_WAIT_FOR_IDLE\|ring full\|did not catch up\|OP2 METAL: F4b-2a: arm 0 \|OP2 KMD: F4b-2a fs\|OP2 FB: b512\|OP2 FB: msm8916 scanout\|panic\|Panic\|OP2 METAL: plugin loaded'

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
    for t in "b529 WRAP PIPE drained" \
             "b529 WRAP PIPE STILL BUSY" \
             "b528 PUBLISH %s w %u rptr %u" \
             "b527 PIPE at %u st0 %08x" \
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

echo "=== b529: do not wrap into a pipe that has not drained ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b529 drain strings, b528"
echo "               publish routing, b527 snapshots, b524's guard"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo2"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b520 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: bundle present (b529 does not change it) -- system flash will be SKIPPED"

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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b529-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b529, live capture ${LIVE_SECS}s ==="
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
echo "    --- each wrap: did the pipe drain, and what did the next draw do? ---"
python3 - "$L" <<'PY'
import re, sys

DRAIN = re.compile(r"b529 WRAP PIPE (drained|STILL BUSY),? rbbm 0x([0-9a-f]+)")
PIPE  = re.compile(r"b527 PIPE at (\d+) st0 ([0-9a-f]{8}) st1 ([0-9a-f]{8}) "
                   r"st2 ([0-9a-f]{8}) st3 ([0-9a-f]{8}) st4 ([0-9a-f]{8}) "
                   r"me ([0-9a-f]{8}) ([0-9a-f]{8}) ([0-9a-f]{8})")
WRAP  = re.compile(r"b526 WRAP draw (\d+) \((\S+)\): at (\d+) pad (\d+)")
CTL   = re.compile(r"control into the driver.*?fences (\d+)/(\d+).*?first (\S+)")

# bit 0 is ALWAYS_ON, not busy -- the driver aliases them, so it is dropped
# here rather than shown as a false "HI busy" on every single line.
BITS = {14: "CP_NRT", 15: "VBIF", 18: "RB", 19: "PC_DCALL", 24: "SP",
        25: "TPL1", 27: "VSC", 29: "HLSQ", 30: "GPU_NOHC", 31: "GPU",
        1: "CP_ME", 2: "CP_PFP", 16: "TSE", 23: "UCHE"}

def names(v):
    out = [n for b, n in sorted(BITS.items()) if (v >> b) & 1]
    return ",".join(out) if out else "idle"

events, cur = [], None
with open(sys.argv[1], "r", errors="replace") as fh:
    for line in fh:
        line = line.rstrip("\r\n")
        m = DRAIN.search(line)
        if m:
            cur = {"drain": m.group(1), "drainSt": int(m.group(2), 16),
                   "st": None, "me": None, "at": None, "ctl": None}
            events.append(cur)
            continue
        m = PIPE.search(line)
        if m:
            # A PIPE line with no DRAIN line before it would be a wrap that
            # committed without the new wait having run -- record it as "?"
            # rather than silently dropping the wrap from the table.
            if cur is None:
                cur = {"drain": "?", "drainSt": 0, "st": None, "me": None,
                       "at": None, "ctl": None}
                events.append(cur)
            g = m.groups()
            cur["at"] = int(g[0])
            cur["st"] = [int(x, 16) for x in g[1:6]]
            cur["me"] = [int(x, 16) for x in g[6:9]]
            continue
        m = WRAP.search(line)
        if m and cur is not None:
            cur["draw"] = int(m.group(1))
            continue
        m = CTL.search(line)
        if m and cur is not None and cur["ctl"] is None:
            cur["ctl"] = (int(m.group(1)), int(m.group(2)), m.group(3))

if not events:
    print("      no wrap at all -- nothing was tested. Say so, do not read the boot.")
    raise SystemExit(0)

for i, e in enumerate(events, 1):
    print("      wrap %d at wptr %s" % (i, e["at"] if e["at"] is not None else "?"))
    print("        pipe before the commit: %s   (rbbm 0x%08x)"
          % (e["drain"], e["drainSt"]))
    if e["st"]:
        print("        st0 entry   %s" % names(e["st"][0]))
        print("        st1 after pad %s" % names(e["st"][1]))
        print("        st2 after wait+drain %s" % names(e["st"][2]))
        print("        st3 after WPTR=0 %s" % names(e["st"][3]))
        print("        st4 after drain %s" % names(e["st"][4]))
    if e["ctl"]:
        print("        the draw after it: fences %d/%d first %s" % e["ctl"])
    else:
        print("        the draw after it: no line -- it never reported")
    print()

print("      --- THE READING ---")
ok = [e for e in events if e["drain"] == "drained"]
busy = [e for e in events if e["drain"] == "STILL BUSY"]
if not ok:
    print("      every wrap found the pipe STILL BUSY, so none was committed. The")
    print("      pipe never drains within 100 ms -- read the draw that holds it.")
elif any(e["ctl"] and e["ctl"][0] == e["ctl"][1] for e in ok):
    print("      CONFIRMED: the pipe drained before the commit and the draw after")
    print("      the wrap retired its full fence. The missing precondition was the")
    print("      drain, not the pad, the pointer, or the ME.")
else:
    print("      REFUTED: the pipe was quiet at the commit and the draw after the")
    print("      wrap still failed. So the fault is in what the wrap leaves in the")
    print("      ring, not in the pipe's timing.")
if busy:
    print("      (%d wrap(s) refused for a pipe that would not drain.)" % len(busy))
PY

echo
echo "    --- the draws, in the driver's words ---"
grep -a 'control into the driver' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | tail -4
grep -a 'parked at CP_WAIT_FOR_IDLE\|did not catch up' "$L" 2>/dev/null | tr -d '\r' \
    | sed 's/^/    /' | head -3

echo
echo "    --- the display path, unchanged ---"
grep -a 'b512 CTL_FLUSH\|msm8916 scanout ON' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -3

echo "    --- verdict ---"
printf '      panic lines:          %s   (MUST be 0)\n' \
    "$(grep -ac 'OP2 PANIC\|Kernel data abort' "$L" 2>/dev/null || true)"
printf '      wraps taken:          %s   (b528: 1.  More than 1 = the ring cycles)\n' \
    "$(grep -ac 'b527 PIPE at' "$L" 2>/dev/null || true)"
printf '      pipe drained:         %s   (the fix ran)\n' \
    "$(grep -ac 'b529 WRAP PIPE drained' "$L" 2>/dev/null || true)"
printf '      pipe STILL BUSY:      %s   (the pipe would not drain in 100 ms)\n' \
    "$(grep -ac 'b529 WRAP PIPE STILL BUSY' "$L" 2>/dev/null || true)"
printf '      control draws:        %s   (b528: 27)\n' \
    "$(grep -ac 'control into the driver' "$L" 2>/dev/null || true)"
printf '      ... of those 4/4:     %s   (b528: 25)\n' \
    "$(grep -ac 'control into the driver.*fences 4/4' "$L" 2>/dev/null || true)"
printf '      ring full:            %s   (b528: 358.  Must be 0 for a live ring)\n' \
    "$(grep -ac 'ring full' "$L" 2>/dev/null || true)"
printf '      publishes out of range: %s  (b528: 0 -- still must be 0)\n' \
    "$(grep -ac 'b528 PUBLISH.*OUT-OF-RANGE' "$L" 2>/dev/null || true)"
echo
echo "    THE QUESTION, AND IT IS ONE: is the pipe's drain the missing"
echo "    precondition for the wrap?"
echo
echo "    (screen: flash b529, bands OFF, LIVE ${LIVE_SECS}s)"
