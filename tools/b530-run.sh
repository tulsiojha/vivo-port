#!/bin/bash
#
# b530: AN IMPLAUSIBLE POINTER IS NOT A FULL RING -- RE-ESTABLISH IT
#
# WHAT b529 LEFT BEHIND (docs/11 7.36)
#
#   The arm sweep completed and every visible arm retired 4/4. Then, at
#   SpringBoard's first real Metal fill, the ring read:
#
#     F4: CP did not catch up within 128 ms (RPTR=192 WPTR=74244)
#     C3Y: ring full: WPTR=74244 + 780 > 16384
#
#   and from that line on, 640 "ring full" and 320 "did not catch up", every
#   one of them with the SAME frozen pair. Two things were established:
#
#     74244 is the same number in b526, b527, b528 and b529 -- four boots with
#     different histories. A value that does not depend on history is not a
#     value our appends produced, and b528 proved no publish was out of range.
#
#     THE GPU WAS NEVER DEAD. A later C3S sweep at t=156 s retired
#     "fences 8/8" and the periodic health line kept reading status=0x80004001.
#     The ring's bookkeeping died; the hardware did not.
#
#   So the boot did not end because the GPU broke. It ended because nothing in
#   the driver could put the ring back: op2_c3_ring_wrap declines for
#   `wptr >= CP_DWORDS`, op2_gpu_ring_append refuses, and both are right in
#   isolation while together they make the fault permanent for 300 seconds.
#
# THE CHANGE, AND IT IS ONE IDEA
#
#   1. op2_c3_ensure_room checks the RANGE before the room test. The room test
#      is an unsigned add on a value that should be inside the ring, so
#      0xFFFFFF00 + 780 wraps to 0x2C and PASSES -- the same shape as the b515
#      sentinel, a bound the fault can step around.
#
#   2. On an implausible WPTR it calls op2_c3_ring_resync(), which publishes
#      RPTR back as WPTR ("the CP knows of nothing outstanding"), reads it back,
#      and if the register will not hold the value, re-establishes the ring the
#      way ringStart() does: RB_CNTL, RB_BASE, WPTR. Every step reads back and
#      says TOOK or REFUSED, because writing to a register is not the same
#      claim as changing it.
#
#   3. op2_gpu_ring_append range-checks both pointers before any arithmetic.
#      Before this, a WPTR of 0xFFFFFF00 made it return 0xFFFFFF00 as a valid
#      append position and the caller wrote at ring + 0xFFFFFF00.
#
#   Plus one instrument that settles the 74244 question: op2_ring_publish now
#   READS THE REGISTER BACK after writing it. If the read-back is what we wrote,
#   the register is ours and the later 74244 came from somewhere else (the CP
#   writing back despite NO_UPDATE is the remaining candidate). If it is not,
#   then every `start` this driver computed came from a register that does not
#   hold what we put in it.
#
# WHAT EACH ANSWER MEANS
#
#   b530 DRIFT with wrote/read differing
#       -> the register does not hold our writes. The ring accounting is wrong
#          at the source, and b531 stops trusting WPTR and tracks its own.
#   no DRIFT, resync TOOK, and draws retire 4/4 after it
#       -> the pointer left the ring on its own, recovery works, and the ring
#          now survives the fault. b531 finds what moved it.
#   no DRIFT, resync REFUSED
#       -> the CP register block is not answering writes at that point. That is
#          a power/clock question, not a ring question.
#   resync TOOK but draws still fail after it
#       -> recovery of the pointer is not sufficient; the failure is downstream.
#   no resync line at all
#       -> the pointer never left the ring this boot. Say so; do not read it.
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

TAG="${1:-b530}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b530-b1.img"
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

SHOW='b530 DRIFT\\|b530 RING RESYNC\\|b530 ring pointer out of range\\|b528 PUBLISH.*OUT-OF-RANGE\\|b528 WRAP DECLINED\\|b529 WRAP PIPE\\|control into the driver\\|ring full\\|did not catch up\\|OP2 FB: b512\\|OP2 FB: msm8916 scanout\\|panic\\|Panic\\|OP2 METAL: plugin loaded'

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
    for t in "b530 DRIFT %s wrote %u read %u" \
             "b530 RING RESYNC %u: wptr %u rptr %u" \
             "b530 ring pointer out of range" \
             "b529 WRAP PIPE drained" \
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

echo "=== b530: re-establish the ring instead of refusing for the rest of the boot ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b530 DRIFT/RESYNC/RANGE"
echo "               strings, b528 publishes, b529 drain, b524's guard"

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
echo "    rootfs: bundle present (b530 does not change it) -- system flash will be SKIPPED"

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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b530-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b530, live capture ${LIVE_SECS}s ==="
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
echo "    --- does the register keep what we wrote, and did the ring come back? ---"
python3 - "$L" <<'PY'
import re, sys

DRIFT = re.compile(r"b530 DRIFT (\S+) wrote (\d+) read (\d+) rptr (\d+) \((\d+)\)")
RESY  = re.compile(r"b530 RING RESYNC (\d+): wptr (\d+) rptr (\d+) rbbm 0x([0-9a-f]+) me 0x([0-9a-f]+)")
TAKE  = re.compile(r"b530 RING RESYNC (\d+): wrote rptr (\d+), read back (\d+) - TOOK")
REFU  = re.compile(r"b530 RING RESYNC (\d+): wrote rptr (\d+), read back (\d+) - REFUSED")
REPRO = re.compile(r"b530 RING RESYNC (\d+): RB_CNTL 0x([0-9a-f]+) RB_BASE 0x([0-9a-f]+), wptr reads (\d+) (.*)")
RANGE = re.compile(r"b530 ring pointer out of range: WPTR=(\d+) RPTR=(\d+)")
CTL   = re.compile(r"control into the driver's own page.*?fences (\d+)/4")
RINGF = re.compile(r"ring full: WPTR=(\d+) \+ (\d+)")

drif, resy, take, refu, repro, rng, ctl = [], [], [], [], [], [], []
seen_resync = False
for line in open(sys.argv[1], "r", errors="replace"):
    line = line.rstrip("\r\n")
    # A control draw only counts as evidence of recovery if it came AFTER the
    # resync. b529's draws were 4/4 before the pointer left the ring, so
    # "some draw was 4/4" would be satisfied by the failure itself.
    m = CTL.search(line)
    if m:
        ctl.append((m.group(1), seen_resync))
        continue
    for pat, box in ((DRIFT, drif), (RESY, resy), (TAKE, take), (REFU, refu),
                     (REPRO, repro), (RANGE, rng)):
        m = pat.search(line)
        if m:
            box.append(m.groups())
            if pat is RESY:
                seen_resync = True
            break

if not (drif or resy or rng):
    print("      no DRIFT, no RESYNC, no RANGE -- the pointer never left the")
    print("      ring this boot, so nothing here was tested. Do not read it.")
    raise SystemExit(0)

print("      --- does CP_RB_WPTR keep what op2_ring_publish writes? ---")
if drif:
    for who, w, back, rp, n in drif:
        print("      %-2s %-10s wrote %-7s read back %-7s rptr %s" % (n, who, w, back, rp))
    print("      -> THE REGISTER DOES NOT HOLD OUR WRITES. Every `start` this")
    print("         driver computed came from a value it did not put there.")
else:
    print("      no DRIFT: every publish read back exactly what it wrote.")
    print("      -> the register is ours, so the later 74244 was written by")
    print("         something other than op2_ring_publish.")

print()
print("      --- the pointer leaving the ring, and the attempt to put it back ---")
if resy:
    for n, w, rp, rbbm, me in resy:
        print("      resync %-2s wptr %-7s rptr %-6s rbbm 0x%s me 0x%s" % (n, w, rp, rbbm, me))
else:
    print("      (a RANGE refusal with no RESYNC means ensure_room was not the")
    print("       path that saw it -- read the RANGE lines below)")
if rng:
    print("      range refusals in the append: %d  (first WPTR %s, RPTR %s)"
          % (len(rng), rng[0][0], rng[0][1]))
for n, rp, back in take:
    print("      resync %s TOOK: wrote rptr %s, read back %s" % (n, rp, back))
for n, rp, back in refu:
    print("      resync %s REFUSED: wrote rptr %s, read back %s" % (n, rp, back))
for n, cntl, base, back, verdict in repro:
    print("      resync %s reprogrammed: RB_CNTL 0x%s RB_BASE 0x%s -> wptr %s %s"
          % (n, cntl, base, back, verdict))

print()
print("      --- did anything draw AFTER the ring came back? ---")
if ctl:
    after = [c for c in ctl if c[1]]
    print("      control draws seen:        %d  (%d before any resync)"
          % (len(ctl), len(ctl) - len(after)))
    print("      ... after the first resync: %d  (of those, 4/4: %d)"
          % (len(after), sum(1 for c in after if c[0] == "4")))
    if not after:
        print("      no draw was attempted after the resync -- recovery untested")
else:
    print("      no control draw line at all this boot")

print()
print("      --- THE READING ---")
if drif:
    print("      THE REGISTER IS NOT OURS. Recovery cannot be built on a value")
    print("      the hardware will not hold, so b531 tracks the ring position in")
    print("      software and treats CP_RB_WPTR as an output, not a source.")
elif take and any(c[1] and c[0] == "4" for c in ctl):
    print("      RECOVERED. The pointer left the ring, the resync put it back, and")
    print("      draws retired after it. The ring now survives the fault instead")
    print("      of ending the boot -- b531 finds what moved the pointer.")
elif take:
    print("      RECOVERED THE POINTER, NOT THE GPU. The resync took and draws")
    print("      still fail, so the pointer was a symptom. Read what the draws")
    print("      report after the resync line.")
elif refu:
    print("      THE CP BLOCK IS NOT ANSWERING WRITES. That is a power or clock")
    print("      question, not a ring question -- check GDSCR and the CX rail.")
else:
    print("      not enough lines to say.")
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
printf '      DRIFT lines:            %s   (0 = the register keeps our writes)\n' \
    "$(grep -ac 'b530 DRIFT' "$L" 2>/dev/null || true)"
printf '      RING RESYNC attempts:   %s   (0 = the pointer never left the ring)\n' \
    "$(grep -ac 'b530 RING RESYNC [0-9]*: wptr' "$L" 2>/dev/null || true)"
printf '      ... TOOK:               %s\n' \
    "$(grep -ac 'b530 RING RESYNC.*TOOK' "$L" 2>/dev/null || true)"
printf '      ... REFUSED:            %s\n' \
    "$(grep -ac 'b530 RING RESYNC.*REFUSED' "$L" 2>/dev/null || true)"
printf '      append range refusals:  %s   (a wild write that did NOT happen)\n' \
    "$(grep -ac 'b530 ring pointer out of range' "$L" 2>/dev/null || true)"
printf '      control draws:          %s   (b529: 4, all 4/4)\n' \
    "$(grep -ac 'control into the driver' "$L" 2>/dev/null || true)"
printf '      ... of those 4/4:       %s\n' \
    "$(grep -ac 'control into the driver.*fences 4/4' "$L" 2>/dev/null || true)"
printf '      ring full:              %s   (b529: 640.  Must be near 0)\n' \
    "$(grep -ac 'ring full' "$L" 2>/dev/null || true)"
printf '      did not catch up:       %s   (b529: 320)\n' \
    "$(grep -ac 'did not catch up' "$L" 2>/dev/null || true)"
echo
echo "    THE QUESTION, AND IT IS TWO: does CP_RB_WPTR hold what we write, and"
echo "    can the ring be re-established without ending the boot?"
echo
echo "    (screen: flash b530, bands OFF, LIVE ${LIVE_SECS}s)"
