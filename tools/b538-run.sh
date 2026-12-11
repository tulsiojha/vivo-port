#!/bin/bash
#
# b538: THE TARGET IS CHOSEN BY SIZE, ONCE -- so the arm table has 15 samples
#       per arm instead of one
#
# WHAT b537 ACTUALLY MEASURED (not what its verdict file said)
#
#   b537's verdict concluded "the CONTROL draw did not return". It returned
#   29 times out of 29. Every ENTER (control) is followed by its readback
#   line, and the surface draw was never CALLED -- the b524 guard returned
#   before drawInto and printed its own refusal, 210 times:
#
#     b524 surface 3 (256x1 pitch 512) holds 128 dwords, too small for a
#         64 box (4096 dwords) - ... refusing
#
#   Two errors made that verdict: the trace fired on `gOP2FsWhere == 14`,
#   which never clears, so F4b-1's own draw printed it too (line 5301's
#   ENTER is followed by "ARM where 99 prog 0"); and the absence of
#   ENTER (surface) was blamed on the preceding draw without checking that
#   the code that prints it had been reached.
#
# THE REAL DEFECT, AND IT IS THE PLUGIN'S
#
#   gSurfaceId was assigned for EVERY texture that carried a surface, so it
#   meant "the last IOSurface any texture was created from". Before the first
#   swap that was the display (surface 2, 1242x2208) and the sweep measured
#   ONE REAL PASS. After the swap SpringBoard created a 256x1 helper, the
#   latch moved to it, and every later arm was refused before submission.
#
#   Over 15 sweeps b537 produced: 15 ok-1 verdicts (one per arm), 209 kr
#   verdicts, 210 refusals. One sample per arm, not fifteen.
#
# WHAT b538 CHANGES -- ONE VARIABLE
#
#   op2_texture_from now latches the FIRST texture whose descriptor can hold
#   the box (>= 64 in both dimensions), and never replaces it. Every pass of
#   every sweep draws into the same surface, so a difference between two
#   passes cannot be a difference of target. A descriptor that reports no
#   size is not a candidate, and is counted.
#
#   The kernel's trace and the bind-only block now also require gOP2FsArm,
#   which is true only for the draw that belongs to a SHADED submission. That
#   is a MEASUREMENT fix, not a behaviour change: the bind-only block already
#   only fired inside an arm draw, and gating on the arm flag is what lets
#   its cap mean "once per pass" instead of "4 per boot".
#
# WHAT EACH OUTCOME MEANS
#
#   target WxH with W<64 or H<64      the latch is still wrong; the boot
#                                     measures nothing and says so
#   refusals > 0                      the table below has fewer samples than
#                                     passes; read the count, not the table
#   arm 15 still 0xffffffff           the bind retires alone and the SP still
#                                     loads nothing -- the route is "select at
#                                     INIT", and this is now a measured claim
#                                     over N passes rather than one
#   any arm 0x40404040 / 0x80808080   the bind loaded; read which copy
#
# A PLUGIN CHANGE, SO A FULL SYSTEM FLASH. SKIP_ROOTFS is refused.
#
# THE CMDLINE IS b520's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b538}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b538-b1.img"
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
    local img="$1" bad=0 dump=/tmp/b538-preflight.strings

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
             "b538 arm15 drawInto ENTER (%s) wptr %u rptr %u me 0x%08x" \
             "b538 BIND-ONLY %u STEP 1: room for %u dwords, wptr %u rptr %u" \
             "b538 BIND-ONLY %u STEP 2: submitting %u dwords at %u" \
             "b538 BIND-ONLY %u: %u dwords at %u, fences %u/4" \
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
    # NEGATIVE SIDE -- and it is the only proof that the trace was actually
    # narrowed. b537's two trace strings must be ABSENT, or this boot is
    # b537 again and its 29 ENTER lines mean nothing.
    for t in "b537 arm14 drawInto ENTER" "b537 BIND-ONLY"; do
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

echo "=== b538: choose the target by size, then read the table ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: b538 trace + bind-only present, b537 trace ABSENT,"
echo "               cpus=2 + metal=2 present, op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-0}"
if [[ "$SKIP_ROOTFS" == "1" ]]; then
    echo "!! SKIP_ROOTFS=1 is NOT valid for b538: op2metal changed this round"
    echo "   (the latch, which is the whole point). An old bundle would latch"
    echo "   the 256x1 helper again and every arm after the first would be"
    echo "   refused -- the boot would measure nothing and look like a null."
    exit 2
fi
for s in "b538 sweep: %u slots" "b538 target: surface %u from a %lux%lu" \
         "b538 NO TARGET" "BIND ALONE, THEN DRAW (b537)" \
         "F4b-2a: arm %u" "REFUSED BY NAME (correct)"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b538 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
# NOTE ON THE NEGATIVE SIDE, because it bit once. The rootfs is an HFS image
# that has been overwritten in place many times, so `grep` of the RAW image
# still finds "b537 sweep: %u slots" in blocks the replaced file used to own.
# A raw-image grep can therefore prove a string PRESENT and cannot prove one
# ABSENT. The absence of the old bundle is proved on the built bundle itself
# (out/op2metal/OP2Metal.bundle/OP2Metal), which is where it is decidable.
echo "    rootfs: b538 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b538-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b538, live capture ${LIVE_SECS}s ==="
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
echo "    --- (A) which bundle, and WHICH TARGET ---"
python3 - "$L" <<'PY'
import re, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

SW = re.compile(r"b538 sweep: (\d+) slots, guard at 14, arm 15 last, "
                r"target (\d+) \((\d+)x(\d+), (\d+) rejected\)")
rows = []
for l in lines:
    m = SW.search(l)
    if m:
        rows.append(tuple(int(x) for x in m.groups()))

if not rows:
    print("      NO b538 SWEEP LINE. The device is running a bundle older than")
    print("      b538, and the target was not chosen by size in it. Everything")
    print("      below is then about the old latch -- read (B) before believing")
    print("      any of it.")
else:
    slots = sorted({r[0] for r in rows})
    targets = sorted({(r[1], r[2], r[3]) for r in rows})
    print("      %d sweeps, slot counts %s, target(s) %s"
          % (len(rows), slots,
             ", ".join("%u (%ux%u)" % t for t in targets)))
    print()
    for tid, w, h in targets:
        if tid == 0:
            print("      NO TARGET WAS LATCHED: %u textures carried a surface"
                  % rows[0][4])
            print("      and none could hold a 64 box. Every arm was refused")
            print("      before submission -- this boot measured nothing.")
        elif w < 64 or h < 64:
            print("      TARGET %u IS %ux%u -- STILL TOO SMALL. The latch did"
                  % (tid, w, h))
            print("      not do its job and the sweep is refused after the")
            print("      first pass, exactly as in b537.")
        else:
            print("      TARGET %u IS %ux%u -- it can hold the 64 box. The"
                  % (tid, w, h))
            print("      latch picked a surface by size, and it is the same")
            print("      surface for every pass of every sweep.")
    if len(targets) > 1:
        print()
        print("      MORE THAN ONE TARGET ACROSS SWEEPS: %s" % (targets,))
        print("      That is a target that moved mid-boot -- b537's defect in")
        print("      a different shape. Read the refusal count in (C).")

print()
print("    --- (B) what the KERNEL saw it draw into ---")
DR = re.compile(r"F4b: draw id (\d+) phys 0x([0-9a-f]+) (\d+)x(\d+) pitch (\d+)")
seen = []
for l in lines:
    m = DR.search(l)
    if m:
        seen.append((int(m.group(1)), int(m.group(3)), int(m.group(4)),
                     int(m.group(5))))
if not seen:
    print("      NO surface draw reached the kernel at all.")
else:
    uniq = []
    for s in seen:
        if s not in uniq:
            uniq.append(s)
    print("      %d surface draws, %d distinct surface(s):" % (len(seen), len(uniq)))
    for tid, w, h, pitch in uniq:
        print("        surface %-3u %ux%u pitch %u" % (tid, w, h, pitch))
    print("      This is the kernel's own reading of the surface, not the")
    print("      plugin's -- the two agreeing is what makes (A) a measurement.")
PY

echo
echo "    --- (C) the arm table, and what is missing from it ---"
python3 - "$L" <<'PY'
import re, sys
from collections import defaultdict, Counter

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

ARM = re.compile(r"F4b-2a: arm (\d+) \[([^\]]+)\] -> ok (\d+) fences (\d)/4 "
                 r"changed (\d+)/(\d+) first 0x([0-9a-f]{8})"
                 r"(?: expect 0x([0-9a-f]{8}) (MATCH|MISMATCH)| (CHANGED|UNCHANGED))")

table = defaultdict(list)
for l in lines:
    m = ARM.search(l)
    if m:
        table[int(m.group(1))].append(
            (m.group(2), m.group(3), m.group(4), m.group(5), m.group(6),
             m.group(7), m.group(9) or m.group(10)))

ok1 = 0
for i in sorted(table):
    rows = table[i]
    n_ok = sum(1 for r in rows if r[1] == "1")
    ok1 += n_ok
    firsts = Counter(r[5] for r in rows if r[1] == "1")
    print("      arm %-2d %-34s %2d samples, %2d drew  %s"
          % (i, rows[0][0][:34], len(rows), n_ok,
             " ".join("0x%s x%d" % (f, c) for f, c in firsts.most_common())))

kr = len(re.findall(r"F4b-2a: arm \d+ -> kr", text))
ref = len(re.findall(r"b524 surface \d+ \(\d+x\d+ pitch \d+\) holds", text))
nosurf = len(re.findall(r"no surface with id", text))
sweeps = len(re.findall(r"b538 sweep:", text))

print()
if sweeps == 0:
    print("      NO b538 SWEEP LINE, so the denominator is unknown: the")
    print("      device may be running an older bundle. Read (A) first.")
else:
    print("      sweeps %d, arms per sweep 16 -> %d arm submissions expected"
          % (sweeps, sweeps * 16))
print("      drew (ok 1):        %d   <-- THE NUMBER OF REAL SAMPLES" % ok1)
print("      refused, kr:        %d" % kr)
print("      ... b524 too small: %d" % ref)
print("      ... no such surface: %d" % nosurf)
if ref > 0:
    print()
    print("      %d REFUSALS: the table above has %d real samples out of %d"
          % (ref, ok1, sweeps * 16))
    print("      possible. Read the counts, not the table -- a refusal is not")
    print("      a measurement and an identical answer for every arm is not")
    print("      evidence about the arm.")
if nosurf > 0:
    print()
    print("      %d DRAWS NAMED A SURFACE THE KERNEL DOES NOT HAVE. The"
          % nosurf)
    print("      latched id was freed by a swap -- a different defect from a")
    print("      surface that is too small, and it needs its own fix.")
PY

echo
echo "    --- (D) the bind-only submissions ---"
python3 - "$L" <<'PY'
import re, sys

text = open(sys.argv[1], "r", errors="replace").read()
s1 = len(re.findall(r"b538 BIND-ONLY \d+ STEP 1:", text))
s2 = len(re.findall(r"b538 BIND-ONLY \d+ STEP 2:", text))
DONE = re.compile(r"b538 BIND-ONLY (\d+): (\d+) dwords at (\d+), fences "
                  r"(\d)/4, wrap (\d+)")
done = DONE.findall(text)
retired = [d for d in done if d[3] == "4"]
print("      STEP 1: %d   STEP 2: %d   fence verdicts: %d   retired 4/4: %d"
      % (s1, s2, len(done), len(retired)))
if not done:
    print()
    print("      NO BIND-ONLY SUBMISSION AT ALL. Either arm 15's surface draw")
    print("      was refused (read (C)), or the block's conditions did not")
    print("      hold -- gOP2FsArm is set only for a SHADED draw, so a boot")
    print("      with no arm-15 draw prints none of these lines.")
else:
    for n, dw, start, fences, wrap in done[:6]:
        print("        bind %s: %s dwords at %s, fences %s/4, wrap %s"
              % (n, dw, start, fences, wrap))
    if len(retired) == len(done):
        print("      EVERY bind retired on its own fences, with no draw in")
        print("      its submission. That mechanism is no longer in doubt.")
    else:
        print("      AT LEAST ONE BIND DID NOT RETIRE. That is the finding:")
        print("      the bind wedges alone, and the draw is not the cause.")
PY

echo
echo "    --- (E) the rest of the boot ---"
python3 - "$L" <<'PY'
import re, sys
text = open(sys.argv[1], "r", errors="replace").read()
ctl = re.findall(r"control into the driver's own page 0x[0-9a-f]+: fences (\d)/4",
                 text)
print("      control draws:     %d, of which %d at 4/4"
      % (len(ctl), sum(1 for c in ctl if c == "4")))
print("      ring full:         %d" % len(re.findall(r"ring full", text)))
print("      did not catch up:  %d" % len(re.findall(r"did not catch up", text)))
print("      wraps taken:       %d" % len(re.findall(r"b531 WRAP at", text)))
print("      panic lines:       %d" % len(re.findall(r"(?i)panic", text)))
PY

echo
echo "    --- the target lines, raw ---"
grep -a "b538 " "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -12

echo
echo "    --- verdict ---"
printf "      b538 sweep lines:        %s\n" "$(grep -acF 'b538 sweep:' "$L" || true)"
printf "      b538 target lines:       %s\n" "$(grep -acF 'b538 target:' "$L" || true)"
printf "      b538 NO TARGET:          %s   (MUST be 0)\n" "$(grep -acF 'b538 NO TARGET' "$L" || true)"
printf "      arm15 ENTER lines:       %s\n" "$(grep -acF 'arm15 drawInto ENTER' "$L" || true)"
printf "      b524 refusals:           %s   (b537: 210)\n" "$(grep -acF 'holds ' "$L" | grep -acF 'too small for a' || true)"
printf "      arm verdicts with ok 1:  %s   (b537: 15)\n" "$(grep -a 'F4b-2a: arm ' "$L" | grep -acF '-> ok 1' || true)"
printf "      arm verdicts with kr:    %s   (b537: 209)\n" "$(grep -a 'F4b-2a: arm ' "$L" | grep -acF '-> kr' || true)"
printf "      panic lines:             %s   (MUST be 0)\n" "$(grep -acF 'panic' "$L" || true)"

echo
echo "    THE QUESTION: with the target chosen by size and held for the whole"
echo "    boot, does every arm get a real sample -- and is arm 15 still white?"
echo
echo "    (screen: flash b538, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
