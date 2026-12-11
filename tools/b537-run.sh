#!/bin/bash
#
# b537: WHERE DID ARM 15 STOP? -- a staged trace, and the bundle's own name
#
# WHAT b536 MEASURED (and it is a null with a shape, not a silence)
#
#   The b536 kernel booted, the sweep ran TWICE (two processes), arms 0..13
#   reported in both, the guard reported REFUSED BY NAME in both -- and then
#   the submission path went silent for the remaining 500 s:
#
#     control draws   540 in b535 (480 s)   ->   30 in b536 (540 s)
#     b536 BIND-ONLY lines   0
#     arm 15 verdict         0
#     panic                  0
#
#   Thirty is exactly fifteen per pass: one drawSurface per arm plus the
#   non-arm control, and nothing after. drawSurface prints its control line at
#   the END, so a thread blocked anywhere inside it prints nothing -- and both
#   threads stopping is what "both plugin processes are inside the kernel" looks
#   like from outside.
#
#   That is consistent with two different worlds, and b536 cannot separate
#   them:
#
#     (A) the device is still running the b535 bundle (15 slots, no arm 15)
#     (B) arm 15 ran and the kernel call never returned
#
#   Both print arms 0..13 and the guard identically. So this boot settles (A)
#   and localises (B) at the same time, and neither answer depends on the other.
#
# THE PLUGIN'S ANSWER TO (A): ONE LINE
#
#   `F4b-2a: b537 sweep: %u slots, guard at 14, arm 15 last` at the top of the
#   sweep. 15 slots is the b535 bundle; 16 is this one. One line, and every
#   later line becomes attributable.
#
# THE KERNEL'S ANSWER TO (B): FOUR POINTS, EACH BEFORE A RETURN
#
#   b537 arm14 drawInto ENTER (control|surface)   the top of every arm-14 draw
#   b537 BIND-ONLY n STEP 1: room for ...         before ensure_room/append
#   b537 BIND-ONLY n STEP 2: submitting ...       before sysmem_run
#   b537 BIND-ONLY n: ... fences x/4 ...          after the submission
#
#   and the readback is GONE. It was the only CPU-side read of a pipe-window
#   register in the path, it cannot answer the question this boot asks, and it
#   was the one candidate for a CPU-side stop that would swallow its own IOLog.
#   Removing it means the trace is the submission and nothing else.
#
# WHAT EACH TRACE MEANS
#
#   ENTER (control) only
#       the control draw did not return. The bind was never reached; the fault
#       is in arm 14's ordinary draw, not in the bind.
#   ENTER (control) + ENTER (surface), no STEP 1
#       the surface draw returned before the block, so the guard conditions
#       failed (what != "surface", or the cap, or gOP2EdgeFilling).
#   STEP 1, no STEP 2
#       the block is in ensure_room, the append, or the stream build.
#   STEP 2, no fence line
#       the block is in the SUBMISSION -- the CP executing the bind.
#   fence line, no arm 15 verdict
#       the bind retired and the DRAW that follows it is what blocks.
#   arm 15 verdict with a colour
#       the bind worked; read the colour (0x40404040 page, 0x80808080 upload).
#
# A PLUGIN CHANGE, SO A FULL SYSTEM FLASH. SKIP_ROOTFS is refused.
#
# THE CMDLINE IS b520's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b537}"
LIVE_SECS="${2:-420}"
RECOVERY="out/recovery-b1.img"
IMG="out/b537-b1.img"
FB=~/Downloads/vivo_fastboot/fastboot
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i out
    for i in $(seq 1 "${1:-400}"); do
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

preflight() {
    local img="$1" bad=0 dump=/tmp/b537-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- our bundle would never be loaded"
        bad=1
    fi
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! $img carries op2fb_bands=1 -- the test bands would paint over"
        bad=1
    fi
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! $img does NOT carry cpus=2 -- the phone will boot-loop at ~6 s"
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
            echo "!! op2_gpu=$gpuarg but b513 ran $want"; bad=1
        fi
        if (( gpuarg & (1<<12) )); then
            echo "!! op2_gpu=$gpuarg sets SYSMEM -- that kills the boot at ~4.5 s"
            bad=1
        fi
    fi

    for t in "the wrap, b537" \
             "b537 arm14 drawInto ENTER (%s) wptr %u rptr %u me 0x%08x" \
             "b537 BIND-ONLY %u STEP 1: room for %u dwords, wptr %u rptr %u" \
             "b537 BIND-ONLY %u STEP 2: submitting %u dwords at %u" \
             "b537 BIND-ONLY %u: %u dwords at %u, fences %u/4" \
             "the bind retired with no draw in its submission" \
             "the bind DID NOT retire - it wedges on its own" \
             "b533 REPROGRAM %u: RB_CNTL 0x%08x RB_BASE 0x%08x" \
             "RB_BASE DOES reset the read pointer" \
             "b531 WRAP at %u (%u dwords of" \
             "b526 WRAP draw" "b526 ring draw" \
             "ARM where %u prog %u" \
             "b512 CTL_FLUSH=0x%08x (all blocks" \
             "msm8916 scanout ON %ux%u stride=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the required string \"$t\" -- the build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done
    # NEGATIVE SIDE. b536's tag existed only in the b536 kernel, and the
    # readback line existed only in the b536 kernel too -- its absence is the
    # proof that the instrument was actually removed and not merely unlogged.
    for t in "the wrap, b536" "b536 BIND-ONLY" "readback: FS objoff"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img STILL CONTAINS \"$t\" -- this is the OLD kernel."
            echo "   Do NOT flash it."
            bad=1
        fi
    done
    for t in "b476 parts %u" "b527 PIPE at %u" "b529 WRAP PIPE"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still contains the deleted pad string \"$t\"."; bad=1
        fi
    done
    return $bad
}

echo "=== b537: localise the block, and name the bundle ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: b537 trace present, b536 tag + readback ABSENT,"
echo "               cpus=2 + metal=2 present, op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-0}"
if [[ "$SKIP_ROOTFS" == "1" ]]; then
    echo "!! SKIP_ROOTFS=1 is NOT valid for b537: op2metal changed this round"
    echo "   (the slot-count line). An old bundle would answer question (A)"
    echo "   with b535's sweep and this boot would measure nothing."
    exit 2
fi
for s in "b537 sweep: %u slots" "BIND ALONE, THEN DRAW (b537)" \
         "F4b-2a: arm %u" "REFUSED BY NAME (correct)"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b537 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: b537 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b537-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b537, live capture ${LIVE_SECS}s ==="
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
echo "    --- (A) which bundle is on the device ---"
python3 - "$L" <<'PY'
import re, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

SW = re.compile(r"b537 sweep: (\d+) slots")
slots = [int(m.group(1)) for m in (SW.search(l) for l in lines) if m]
if not slots:
    print("      NO b537 SWEEP LINE. The device is running a bundle older than")
    print("      b537, so question (A) is answered YES -- and arm 15 does not")
    print("      exist in it. The kernel trace below is then about nothing.")
elif set(slots) == {16}:
    print("      %d sweeps, every one reporting 16 slots -- THE b537 BUNDLE IS"
          % len(slots))
    print("      ON THE DEVICE. b536's null was not a stale bundle: arm 15 was")
    print("      submitted, and it is the kernel path that stopped.")
else:
    print("      slot counts seen: %s -- a mix. 15 is the b535 bundle, 16 is"
          % sorted(set(slots)))
    print("      b537. A 15 means that process ran the OLD bundle, which is")
    print("      the answer to (A) whatever the kernel did.")

print()
print("    --- (B) the trace, in the order the kernel printed it ---")
TRACE = re.compile(
    r"b537 (?:(?:arm14 drawInto ENTER \((\w+)\) wptr (\d+) rptr (\d+) "
    r"me 0x([0-9a-f]{8}))"
    r"|(?:BIND-ONLY (\d+) STEP 1: room for (\d+) dwords, wptr (\d+) rptr (\d+))"
    r"|(?:BIND-ONLY (\d+) STEP 2: submitting (\d+) dwords at (\d+))"
    r"|(?:BIND-ONLY (\d+): (\d+) dwords at (\d+), fences (\d+)/4, wrap "
    r"(\d+), rptr (\d+) wptr (\d+) -- (.+)))")
seq = []
for l in lines:
    m = TRACE.search(l)
    if not m:
        continue
    g = m.groups()
    if g[0] is not None:                       # ENTER (control|surface)
        seq.append(("ENTER", g[0], g[1], g[2], g[3]))
    elif g[4] is not None:                     # STEP 1
        seq.append(("STEP1", g[4], g[5], g[6], g[7]))
    elif g[8] is not None:                     # STEP 2
        seq.append(("STEP2", g[8], g[9], g[10], ""))
    else:                                      # the fence verdict
        seq.append(("DONE", g[11], g[12], g[14], g[18]))

if not seq:
    print("      NO TRACE AT ALL -- arm 14 never entered drawInto in this boot.")
    print("      Read (A) first: if the bundle was old, there was nothing to")
    print("      trace.")
else:
    for kind, a, b, c, d in seq:
        if kind == "ENTER":
            print("      ENTER (%s)  wptr %s rptr %s me 0x%s" % (a, b, c, d))
        elif kind == "STEP1":
            print("      STEP 1      bind %s: room for %s, wptr %s rptr %s"
                  % (a, b, c, d))
        elif kind == "STEP2":
            print("      STEP 2      bind %s: submitting %s dwords at %s"
                  % (a, b, c))
        else:
            print("      FENCES      bind %s: %s dwords, fences %s/4 -- %s"
                  % (a, b, c, d))
    print()
    last = seq[-1][0]
    if last == "ENTER":
        where = seq[-1][1]
        if where == "control":
            print("      THE TRACE STOPS AT ENTER (control): the CONTROL draw")
            print("      did not return. The bind was never reached -- the fault")
            print("      is in arm 14's ordinary draw, not in the bind.")
        elif where == "surface":
            print("      THE TRACE STOPS AT ENTER (surface): the surface draw")
            print("      returned before the block, so the guard conditions")
            print("      failed (what != \"surface\", the cap, or the filling")
            print("      flag) and the bind never ran.")
        else:
            print("      THE TRACE STOPS AT AN ENTER OF UNKNOWN KIND: %r" % where)
    elif last == "STEP1":
        print("      THE TRACE STOPS AFTER STEP 1: the block is in ensure_room,")
        print("      the append, or the stream build. STEP 2 was never reached,")
        print("      so nothing was submitted.")
    elif last == "STEP2":
        print("      THE TRACE STOPS AFTER STEP 2: THE SUBMISSION ITSELF IS")
        print("      WHERE THE THREAD STOPS. The CP is executing a stream with")
        print("      no draw in it, and the call does not come back.")
    else:
        print("      THE BIND RETIRED ON ITS OWN FENCES. If the boot then stops,")
        print("      it stops in the DRAW that follows -- read arm 15 below.")

print()
ARM = re.compile(r"F4b-2a: arm 15 \[([^\]]+)\] -> ok (\d+) fences (\d)/4 "
                 r"changed (\d+)/(\d+) first 0x([0-9a-f]{8}) (CHANGED|UNCHANGED)")
arm15 = None
for l in lines:
    m = ARM.search(l)
    if m:
        arm15 = m
print("    --- arm 15's verdict ---")
if arm15 is None:
    print("      arm 15 DID NOT REPORT.")
else:
    first = arm15.group(6)
    print("      fences %s/4, changed %s/%s, first 0x%s, %s"
          % (arm15.group(3), arm15.group(4), arm15.group(5), first,
             arm15.group(7)))
    print("      %s" % {
        "40404040": "THE PAGE COPY RAN -- the bind loaded the program.",
        "80808080": "THE UPLOAD COPY RAN -- the bind loaded the program.",
        "ffffffff": "WHITE -- nothing was loaded, even alone.",
    }.get(first, "UNEXPECTED VALUE -- read it before building on it."))

print()
print("    --- the rest of the boot ---")
def count(p):
    return len(re.findall(p, text))
ctl = re.findall(r"control into the driver's own page 0x[0-9a-f]+: fences (\d)/4", text)
print("      control draws:     %d, of which %d at 4/4"
      % (len(ctl), sum(1 for c in ctl if c == "4")))
print("      arm verdicts:      %d" % count(r"F4b-2a: arm \d+ \["))
print("      ring full:         %d" % count(r"ring full"))
print("      panic lines:       %d" % count(r"(?i)panic"))
PY

echo
echo "    --- the trace, raw ---"
grep -a "b537 " "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -16

echo
echo "    --- verdict ---"
printf "      b537 sweep lines:       %s   (2 = both processes; 16 slots each)\n" "$(grep -acF 'b537 sweep:' "$L" || true)"
printf "      ... reporting 16 slots: %s\n" "$(grep -aF 'b537 sweep:' "$L" | grep -acF '16 slots' || true)"
printf "      arm14 ENTER lines:      %s   (control and/or surface)\n" "$(grep -acF 'arm14 drawInto ENTER' "$L" || true)"
printf "      STEP 1 lines:           %s\n" "$(grep -acF 'STEP 1: room for' "$L" || true)"
printf "      STEP 2 lines:           %s\n" "$(grep -acF 'STEP 2: submitting' "$L" || true)"
printf "      bind fence lines:       %s\n" "$(grep -acF 'dwords at' "$L" | grep -acF 'fences' || true)"
printf "      arm 15 reported:        %s\n" "$(grep -acF 'arm 15 [BIND ALONE' "$L" || true)"
printf "      control draws:          %s   (b536: 30 in 540 s; b535: 540)\n" "$(grep -acF "control into the driver's own page" "$L" || true)"
printf "      panic lines:            %s   (MUST be 0)\n" "$(grep -acF 'panic' "$L" || true)"

echo
echo "    THE QUESTION: which bundle is running, and -- if arm 15 exists -- at"
echo "    which of the four points the kernel stops."
echo
echo "    (screen: flash b537, bands OFF, LIVE ${LIVE_SECS}s)"
