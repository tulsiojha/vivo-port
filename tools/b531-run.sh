#!/bin/bash
#
# b531: DO NOT WALK A PAD -- RE-ESTABLISH THE RING
#
# WHAT b530 PROVED (docs/11 7.37)
#
#   DRIFT 0 across 24 publishes: CP_RB_WPTR HOLDS WHAT WE WRITE. The 74244 that
#   four boots ended on was written by hardware, not misread and not by us.
#
#   RBBM_STATUS reads 0x80004001 (ALWAYS_ON|CP_NRT|GPU) on all 56 drain attempts
#   of a boot where 25 control draws retired 4/4 with changed 4096/4096 and the
#   CP never failed to catch up. Those bits are NOT a pipe-busy signal, so
#   b529's predicate can never pass and refuses the wrap for ever -- ring full
#   went 640 -> 1162. b528's st2 conclusion is withdrawn in 7.37.
#
#   The ring's own accounting was right: 40 draws, wptr == rptr at each,
#   8501 -> 15224, then genuinely full at 15375 + 1024 > 16384.
#
# WHY THIS IS NOT THE PAD VARIANT YOU MIGHT EXPECT
#
#   The pad is `pad` ZERO dwords -- ~504 TYPE-0 packets writing CP register 0.
#   b526 fixed their parity, never their content, so "one skipped NOP instead"
#   looks untested. It is not: A306_D4_NOP_PAD and A306_D4_TYPE2_PAD are both 0
#   in the source BECAUSE b457 and b458 measured them, and each wedged the CP at
#   "rptr 80 of 138", inside a packet, me=0x20000000, while the zero pad at the
#   same WPTRs stayed clean. Both encodings are closed by measurement.
#
# THE CHANGE, AND IT IS ONE
#
#   Stop walking a pad. ringStart() builds a working ring from nothing every
#   boot with RB_CNTL, RB_BASE, WPTR = 0; b530 already wrote that sequence as
#   op2_c3_ring_resync(). b531 calls it from the wrap, logs RPTR on both sides
#   and reads WPTR back, and returns 1 without writing a single pad dword.
#
#   The RBBM drain predicate is dropped at the same time, and that is not a
#   second variable: with it in place the wrap never runs, so the first one
#   could not be tested at all.
#
# WHAT EACH ANSWER MEANS
#
#   "the CP took it" and the draw after the wrap retires 4/4
#       -> THE WRAP IS FIXED, by not being a pad. The ring cycles, the sweep
#          completes, and F4b-2a has a live pipe for the whole boot.
#   "the CP took it" but the draw after still retires 0/4
#       -> the CP reset but the stream at offset 0 is not fetched. The pad was
#          never the fault and neither is the pointer.
#   "the CP DID NOT take it" (rptr did not move)
#       -> RB_BASE does not reset the read pointer on this hardware. A wrap
#          then needs a second buffer, not a second pointer.
#   no b531 line at all
#       -> the wrap was never reached; nothing was tested. Do not read it.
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

TAG="${1:-b531}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b531-b1.img"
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

SHOW='b531 WRAP\\|b530 RING RESYNC\\|b530 DRIFT\\|control into the driver\\|ring full\\|did not catch up\\|b529 WRAP PIPE\\|b528 PUBLISH.*OUT-OF-RANGE\\|OP2 FB: b512\\|OP2 FB: msm8916 scanout\\|panic\\|Panic\\|OP2 METAL: plugin loaded'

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
    for t in "b531 WRAP at %u (%u dwords of" \
             "b530 RING RESYNC %u: wptr %u rptr %u" \
             "b530 DRIFT %s wrote %u read %u" \
             "b529 WRAP PIPE STILL BUSY" \
             "b528 PUBLISH %s w %u rptr %u" \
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

echo "=== b531: do not walk a pad -- re-establish the ring ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b531 WRAP string, b530"
echo "               resync + drift, b528 publishes, b524's guard"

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
echo "    rootfs: bundle present (b531 does not change it) -- system flash will be SKIPPED"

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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b531-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b531, live capture ${LIVE_SECS}s ==="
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
echo "    --- each wrap: did the ring come back, and what did the next draw do? ---"
python3 - "$L" <<'PY'
import re, sys

WRAP = re.compile(r"b531 WRAP at (\d+) \((\d+) dwords of pad NOT written\): "
                  r"re-established the ring, rptr (\d+) -> (\d+) wptr (\d+)( - the CP (?:took|DID NOT take) it)?")
CTL  = re.compile(r"control into the driver's own page.*?fences (\d+)/4")
RESY = re.compile(r"b530 RING RESYNC (\d+): wptr (\d+) rptr (\d+)")
DRIFT= re.compile(r"b530 DRIFT (\S+) wrote (\d+) read (\d+)")

wraps, ctl, resy, drift = [], [], [], []
pending = None
for line in open(sys.argv[1], "r", errors="replace"):
    line = line.rstrip("\r\n")
    m = WRAP.search(line)
    if m:
        g = m.groups()
        pending = {"at": int(g[0]), "pad": int(g[1]), "rp0": int(g[2]),
                   "rp1": int(g[3]), "wp": int(g[4]), "ctl": None,
                   "took": (g[3] != g[2]) or (int(g[3]) < 64)}
        wraps.append(pending)
        continue
    m = CTL.search(line)
    if m:
        ctl.append(m.group(1))
        if pending is not None and pending["ctl"] is None:
            pending["ctl"] = m.group(1)
        continue
    m = RESY.search(line)
    if m:
        resy.append(m.groups()); continue
    m = DRIFT.search(line)
    if m:
        drift.append(m.groups()); continue

if not wraps and not resy:
    print("      no b531 WRAP line and no resync -- the wrap was never reached,")
    print("      so nothing was tested. Do not read this boot.")
    raise SystemExit(0)

if wraps:
    print("      #  at      pad    rptr before -> after   wptr   the draw after it")
    for i, w in enumerate(wraps, 1):
        verdict = ("rptr MOVED" if w["rp1"] != w["rp0"] else "rptr DID NOT MOVE")
        print("      %-2d %-7d %-6d %-11d -> %-8d %-6d %s  (%s)"
              % (i, w["at"], w["pad"], w["rp0"], w["rp1"], w["wp"],
                 ("fences %s/4" % w["ctl"]) if w["ctl"] else "no line", verdict))
    print()
    moved = [w for w in wraps if w["rp1"] != w["rp0"]]
    good  = [w for w in wraps if w["ctl"] == "4"]
    print("      wraps taken:              %d" % len(wraps))
    print("      ... rptr moved:           %d   (RB_BASE resets the read pointer)" % len(moved))
    print("      ... draw after retired 4/4: %d" % len(good))
else:
    print("      no b531 WRAP line -- see the RING RESYNC lines below")

if resy:
    print()
    print("      --- the resync's own account ---")
    for n, w, rp in resy:
        print("      resync %s wptr %s rptr %s" % (n, w, rp))
if drift:
    print("      DRIFT lines: %d (b530: 0 -- still must be 0)" % len(drift))

print()
print("      --- THE READING ---")
if not wraps:
    print("      the wrap never ran. Nothing here tests b531.")
elif good and len(good) == len(wraps):
    print("      FIXED. Every wrap re-established the ring and the draw after it")
    print("      retired 4/4. The pad was never necessary -- walking it was the")
    print("      fault, and the ring now cycles without one.")
elif moved:
    print("      THE CP TOOK THE NEW RING BUT THE STREAM AT OFFSET 0 STILL FAILS.")
    print("      So neither the pad nor the pointer is the fault: what fails is")
    print("      the first fetch after a reset. Read what the draw reports.")
else:
    print("      RB_BASE DOES NOT RESET THE READ POINTER. rptr did not move, so a")
    print("      mid-boot re-establish is not a wrap on this hardware and the ring")
    print("      needs a second buffer rather than a second pointer.")
PY

echo
echo "    --- the draws, in the driver's words ---"
grep -a 'control into the driver' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | tail -4
grep -a 'did not catch up' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -2

echo
echo "    --- the display path, unchanged ---"
grep -a 'b512 CTL_FLUSH\|msm8916 scanout ON' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -3

echo "    --- verdict ---"
printf '      panic lines:            %s   (MUST be 0)\n' \
    "$(grep -ac 'OP2 PANIC\|Kernel data abort' "$L" 2>/dev/null || true)"
printf '      wraps taken:            %s   (b530: 0 -- the predicate refused them)\n' \
    "$(grep -ac 'b531 WRAP at' "$L" 2>/dev/null || true)"
printf '      ... CP took the ring:   %s\n' \
    "$(grep -ac 'b531 WRAP at.*the CP took it' "$L" 2>/dev/null || true)"
printf '      ... CP did NOT take it: %s\n' \
    "$(grep -ac 'b531 WRAP at.*DID NOT take' "$L" 2>/dev/null || true)"
printf '      RING RESYNC attempts:   %s\n' \
    "$(grep -ac 'b530 RING RESYNC [0-9]*: wptr' "$L" 2>/dev/null || true)"
printf '      DRIFT lines:            %s   (b530: 0 -- the register is truthful)\n' \
    "$(grep -ac 'b530 DRIFT' "$L" 2>/dev/null || true)"
printf '      control draws:          %s   (b530: 25)\n' \
    "$(grep -ac 'control into the driver' "$L" 2>/dev/null || true)"
printf '      ... of those 4/4:       %s   (b530: 25)\n' \
    "$(grep -ac 'control into the driver.*fences 4/4' "$L" 2>/dev/null || true)"
printf '      ring full:              %s   (b530: 1162.  Must be near 0)\n' \
    "$(grep -ac 'ring full' "$L" 2>/dev/null || true)"
printf '      did not catch up:       %s   (b530: 0)\n' \
    "$(grep -ac 'did not catch up' "$L" 2>/dev/null || true)"
echo
echo "    THE QUESTION, AND IT IS ONE: can the ring be re-established mid-boot,"
echo "    and does the first stream after it execute?"
echo
echo "    (screen: flash b531, bands OFF, LIVE ${LIVE_SECS}s)"
