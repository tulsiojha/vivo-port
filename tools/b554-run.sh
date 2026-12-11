#!/bin/bash
#
# b554: DOES A NAME THAT EXISTS BEFORE THE FIRST DRAW SELECT THE PROGRAM?
#
# WHERE b553 LEFT IT
#
#   b553 put kIr3MovQuarter on the FS page with a single static initialiser and
#   every one of the 120 arms drew 0x40404040 -- index 2's own expect, a value
#   that had appeared nowhere else in the series. So the chain is now mapped end
#   to end: the register names the FS page (b550), the entry is instruction 0
#   (b551), the program is taken ONCE by the first draw (b552), and what it
#   takes is whatever the page held at that draw (b553).
#
#   What b553 could not do was SELECT anything: index 2 was a constant, not a
#   name. Every boot from b514 to b553 carried a name into the kernel inside a
#   submission that also drew, and by then the draw it would have named was 65
#   draws old (b552). That is a lifecycle defect, not a register one.
#
# WHAT b554 CHANGES -- AND IT IS STILL ONE VARIABLE
#
#   A name now exists before the first draw of the boot.
#
#   kernel   OP2KMD.h     a fourth submission kind, SUB_DECLARE (4u): select
#                         the program `fsName` names and draw NOTHING.
#            OP2AGX.cpp   the branch, with SUB_SHADED's refusal contract: an
#                         unknown name is refused BY NAME, ok 0 / status != 0,
#                         and the selection is left untouched.
#            OP2GPU8916   op2_c3_fs_declare(), which is op2_c3_fs_select() plus
#                         the measurement: how many draws had already reached
#                         drawInto when the name arrived.
#   plugin   OP2Metal.m   op2_declare_once() called at the top of +load, before
#                         the device class is built, with fo1.
#
#   Nothing else moves: same page, same offset, same register, same deferral,
#   same arms, same CMDLINE, same initialiser (index 2).
#
# WHY +load IS EARLY ENOUGH, MEASURED RATHER THAN ASSUMED
#
#   b552's own log, which is already on disk, has
#
#       line 1354  OP2 METAL: plugin loaded (pid 46 backboardd)
#       line 1473  OP2 GPU8916 C3Y: step 0 ...      <- the FIRST draw
#
#   Zero `C3Y: step` lines precede the plugin's load: the first draw of the
#   boot happens after +load, not before it. The 65 unnamed draws b552 counted
#   all fall between those two lines -- they are the draws the plugin itself
#   triggered, plus the compositor's, before its first submission carried a
#   name. So a name said at +load precedes the fetch; a name said at the first
#   commit does not. That is the entire difference between b552 and this boot.
#
# PREDICTION, PRE-REGISTERED
#
#   fo1 is declared, and fo1 rather than fo2 on purpose: the kernel's
#   initialiser is index 2, so the incumbent colour is 0x40404040 and a declare
#   that takes MUST move it. Declaring fo2 would predict the colour already on
#   the panel and could pass with nothing having happened.
#
#       b554 DECLARE "ca_uber_fragment_lp0_cp0_fo1" -> prog 1,
#           0 draw(s) before this name (named 0, initbound 0), expect 80808080
#       b552 DEFERRED BIND after 0 unnamed draws, prog 1 [..fo1]
#       every named draw: first 0x80808080
#
#   The last line is the point. 0x80808080 has never been measured on this path:
#   b514-b552 drew 0xffffffff and b553 drew 0x40404040. And because the SP takes
#   the program once, arm 9 -- which asks for fo2 -- must ALSO draw 0x80808080
#   and report MISMATCH. That is a second, independent confirmation in the same
#   log that later names cannot move a program that is already latched.
#
# THE ANSWERS, AND WHAT EACH ONE MEANS
#
#   0 draws, 0x80808080
#       THE NAME SELECTS THE PROGRAM. F4b-2a's mechanism is complete: the
#       program a draw runs is the one its name selected, given the name exists
#       before the first fetch. What is left is plumbing, not a question.
#   0 draws, 0x40404040
#       the declare reached the kernel before any draw and still did not decide
#       the program. Then the page write at the first draw is not what
#       drawPrepare() puts there, and the next question is that write -- read
#       the DEFERRED BIND line before believing anything else.
#   N > 0 draws
#       the name arrived after N draws had already been made, so no timing of a
#       userland declare can precede the fetch, and the selection has to come
#       from a source that exists at boot. The count itself is the answer.
#   0xffffffff
#       neither the declare nor the initialiser decided it. Read the DECLARE
#       line: a refusal is printed there by name.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b554}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b554-b1.img"
FB=~/Downloads/vivo_fastboot/fastboot
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    # b543: `[ -n "$out" ]` called host noise a device -- attempts 2-8 said
    # "device present" after the phone had left the bus. Require the mode
    # word the format actually carries, and report what was rejected.
    local i out lastnoise=""
    for i in $(seq 1 "${1:-400}"); do
        if out=$(fb "$FB" devices 2>/dev/null); then
            case "$out" in
            *fastboot*) return 0 ;;
            esac
            [ -n "$out" ] && lastnoise="$out"
        fi
        sleep 1
    done
    if [ -n "$lastnoise" ]; then
        echo "    (no device; last non-device output was: $(printf '%s' "$lastnoise" | head -1))" >&2
    fi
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
             "b545 FS LEN %u (b544 ran 1) FS OFF %u (was %u)" \
             "b554 DECLARE \"%s\" -> prog %d, %u draw(s) before this name" \
             "b553 INITIAL PROG %u [%s] expect %08x" \
             "b552 DEFERRED BIND after %u unnamed" \
             "b552 FS PROG name %u [%s] instr0" \
             "b550 FS OBJ_START = %s 0x%08x (off 0), FS page 0x%08x" \
             "b543 PROG kIr3FsProbeXY" \
             "b543 PROG kIr3FsProbe (NOT uploaded)" \
             "b542 CONST c0 0x%08x" \
             "histogram: %u distinct in %u changed" \
             "b538 arm15 drawInto ENTER (%s) wptr %u rptr %u me 0x%08x" \
             "b540 INIT-BIND STEP 1: room for %u dwords" \
             "b540 INIT-BIND STEP 2: submitting %u dwords at %u" \
             "b540 INIT-BIND: %u dwords at %u, fences %u/4" \
             "the program is in the SP's store before any draw" \
             "the bind DID NOT retire before the first draw" \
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
    for t in "b548 FS PROG kIr3FsPad2XY" \
             "b551 FS PROG name %u [%s] instr2" \
             "b549 SHARED +%u = kIr3FsPad2XY" \
             "b547 PROG kIr3FsPad2XY" \
             "b546 PROG SHIFT" \
             "b544 FS LEN %u (was %u)" \
             "b541 PAGE: kIr3MovQuarter" \
             "b537 arm14 drawInto ENTER" "b537 BIND-ONLY" \
             "b539 BIND-ONLY" "b538 BIND-ONLY" \
             "the bind retired with no draw in its submission"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img STILL CONTAINS \"$t\" -- this is the OLD kernel."
            echo "   Do NOT flash it."
            bad=1
        fi
    done
    # A CONSTANT IS NOT A STRING. The experiment is a value in a data array,
    # so `strings` cannot see it: this searches the image for the sixteen
    # bytes of the new c0 and proves the old sixteen are gone. Either half
    # alone would pass on a stale build.
    # A PROGRAM IS NOT A STRING EITHER. The experiment is four dwords in a
    # data array, so this searches the image for the NEW quad and proves the
    # OLD one is absent. -O2 folds kIr3FsProbe's dwords into the print as
    # immediates, so the old array is not emitted at all -- the absence is a
    # fact about the build, which is why the print that references it exists.
    # b547 -- THE WHOLE TEN-DWORD ARRAY, because the interesting half is not
    # unique: Pad2XY's instructions 2 and 3 are byte-identical to CopyConst's
    # instructions 0 and 1, and CopyConst is still emitted for the VS. Only the
    # full array (nop, nop, mov, mov, end) names this build. And the b543 quad
    # must be ABSENT: ProbeXY is no longer referenced by any upload.
    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); n=struct.pack("<10I",0,0,0,0,0x00000000,0x20244000,0x00000001,0x20244001,0,0x03000000); o=struct.pack("<4I",0x00000000,0x20244002,0x00000001,0x20244003); sys.exit(0 if (n in d and o not in d) else 1)' "$img"; then
        echo "!! $img does not carry the b547 Pad2XY array, or still carries the b543 quad."
        echo "   The build did not take. Do NOT flash it."
        bad=1
    fi
    for t in "b476 parts %u" "b527 PIPE at %u" "b529 WRAP PIPE"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still contains the deleted pad string \"$t\"."; bad=1
        fi
    done
    return $bad
}

echo "=== b554: does a name that exists before the first draw select the program? ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight (kernel AND plugin changed this round): the b554 DECLARE"
echo "               string is IN the kernel, b553 INITIAL PROG is still IN as"
echo "               the fallback, the b551 string is ABSENT, cpus=2 + metal=2,"
echo "               op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-0}"
# b554 CHANGES THE PLUGIN AS WELL AS THE KERNEL, so this is NOT a
# kernel-only round: SKIP_ROOTFS=1 would run the new kernel against a bundle
# that never declares, and the DECLARE line would be missing for a reason
# that has nothing to do with the experiment. The full flash is required, and
# the checks below prove the rootfs really carries the b554 bundle before
# anything runs.
if [[ "$SKIP_ROOTFS" == "1" ]]; then
    echo "    SKIP_ROOTFS=1: kernel-only round, the system partition is left alone"
fi
for s in "b554: DECLARE" "b540 sweep %u/%u" \
         "b539 box target: surface %u from a %lux%lu" \
         "b539 NO TARGET" "PLAIN DRAW, AFTER THE INIT BIND (b540)" \
         "F4b-2a: arm %u" "REFUSED BY NAME (correct)"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b554 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
# NEGATIVE SIDE, ON THE BUNDLE AND NOT ON THE IMAGE. The rootfs is an HFS
# image overwritten in place many times, so `grep` of the raw image still
# finds "b538 sweep" in blocks the replaced file used to own. Absence is only
# decidable on the built bundle, which is where it is checked.
for s in "b538 sweep:" "b538 target:" "b539 sweep:"; do
    if strings -a out/op2metal/OP2Metal.bundle/OP2Metal | grep -qF "$s"; then
        echo "!! the built bundle STILL CONTAINS \"$s\" -- the build did not"
        echo "   take, or build.sh was not re-run after the edit."
        exit 2
    fi
done
echo "    rootfs: b554 bundle present (the plugin changes this round)"
echo "    bundle: b538 sweep/target strings ABSENT (proved on the binary)"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "$SKIP_ROOTFS" != "1" ]]; then
echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b538-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b554, live capture ${LIVE_SECS}s ==="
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

SW = re.compile(r"b540 sweep (\d+)/(\d+): (\d+) slots, guard at 14, "
                r"arm 15 last, target (\d+) \((\d+)x(\d+), (\d+) rejected\)")
rows = []
for l in lines:
    m = SW.search(l)
    if m:
        rows.append(tuple(int(x) for x in m.groups()))

if not rows:
    print("      NO b540 SWEEP LINE. The device is running a bundle older than")
    print("      b540, so the bind is still in the sweep and the route is not")
    print("      the one this boot tests. Read (D) before believing the table.")
else:
    slots = sorted({r[2] for r in rows})
    targets = sorted({(r[3], r[4], r[5]) for r in rows})
    passes = sorted({r[0] for r in rows})
    total = max(r[1] for r in rows)
    print("      %d sweep lines, passes %s of %u, slot counts %s, target(s) %s"
          % (len(rows), passes, total, slots,
             ", ".join("%u (%ux%u)" % t for t in targets)))
    print()
    if len(passes) == total and passes == list(range(1, total + 1)):
        print("      ALL %u PASSES RAN, in order, from the same process." % total)
    else:
        print("      PASS COVERAGE IS INCOMPLETE: saw %s of 1..%u." % (passes, total))
        print("      A pass that never printed is a pass that wedged or was")
        print("      never reached -- read (C) for which arm it stopped on.")
    print()
    for tid, w, h in targets:
        if tid == 0:
            print("      NO TARGET WAS LATCHED: %u textures carried a surface"
                  % rows[0][6])
            print("      and none could hold a 64 box. Every arm was refused")
            print("      before submission -- this boot measured nothing.")
        elif w < 64 or h < 64:
            print("      TARGET %u IS %ux%u -- STILL TOO SMALL. The latch did"
                  % (tid, w, h))
            print("      not do its job and the sweep is refused after the")
            print("      first pass, exactly as in b537.")
        else:
            print("      TARGET %u IS %ux%u -- it can hold the 64 box, and it"
                  % (tid, w, h))
            print("      is the same surface for every pass of every sweep.")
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
sweeps = len(re.findall(r"b540 sweep \d+/\d+:", text))
nofill = len(re.findall(r"F4: no surface id -- nothing to fill", text))
notgt = len(re.findall(r"b539 NO TARGET", text))

print()
if sweeps == 0:
    print("      NO b540 SWEEP LINE, so the denominator is unknown: the")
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
print()
if nofill == 0:
    print("      THE FILL RAN IN EVERY PROCESS THAT REACHED IT: 0 processes")
    print("      printed \"F4: no surface id -- nothing to fill\".")
else:
    print("      %d PROCESSES REACHED THE FILL WITH NO SURFACE." % nofill)
    print("      This is NOT the latch and NOT a b538 regression -- b539")
    print("      removed the size rule from gSurfaceId and the count went")
    print("      UP. Those processes create a texture with surface=0x0")
    print("      first, which cannot set gSurfaceId at all; b537 got the")
    print("      display texture first by allocation order and this boot")
    print("      did not. The fill is a race the driver does not control.")
    print("      NOTE THE CHAIN: the fill returns early, so those processes")
    print("      also never reach the draw or the sweep.")
if notgt > 0:
    print()
    print("      %d NO TARGET lines: that many processes reached the sweep"
          % notgt)
    print("      with no surface able to hold the box.")
PY

echo
echo "    --- (D) the bind, before the first draw ---"
python3 - "$L" <<'PY'
import re, sys

text = open(sys.argv[1], "r", errors="replace").read()

s1 = len(re.findall(r"b540 INIT-BIND STEP 1:", text))
s2 = len(re.findall(r"b540 INIT-BIND STEP 2:", text))
FIRST = re.compile(r"b540 INIT-BIND STEP 1: room for (\d+) dwords, wptr "
                   r"(\d+) rptr (\d+), first draw is \((\w+)\)")
DONE = re.compile(r"b540 INIT-BIND: (\d+) dwords at (\d+), fences (\d)/4, "
                  r"wrap (\d+)")

first = FIRST.findall(text)
done = DONE.findall(text)

print("      STEP 1: %d   STEP 2: %d   fence verdicts: %d" % (s1, s2, len(done)))
if first:
    need, wptr, rptr, what = first[0]
    print("      the bind preceded a (%s) draw, at wptr %s rptr %s"
          % (what, wptr, rptr))
if not done:
    print()
    print("      THE INIT BIND NEVER REPORTED A FENCE VERDICT. Either it was")
    print("      never reached (no drawInto ran at all) or it stopped inside")
    print("      the submission. No STEP 1 at all means no drawInto ran.")
else:
    for dw, start, fences, wrap in done:
        print("      %s dwords at %s, fences %s/4, wrap %s"
              % (dw, start, fences, wrap))
    ok = [d for d in done if d[2] == "4"]
    print()
    if len(done) == 1 and len(ok) == 1:
        print("      THE BIND RETIRED 4/4 BEFORE THE FIRST DRAW, exactly once.")
        print("      Whether it LOADED is (C): if the arms are still")
        print("      0xffffffff, ordering was not the reason either, and the")
        print("      route is the SP's own store rather than any bind.")
    elif len(done) > 1:
        print("      THE BIND RAN %d TIMES. gOP2InitBound is per-process and"
              % len(done))
        print("      TWO processes load the bundle, so one per process is")
        print("      correct -- one per BOOT would be wrong. Read (C) with")
        print("      that in mind.")
    else:
        print("      THE BIND DID NOT RETIRE BEFORE THE FIRST DRAW. b537")
        print("      measured 8/8 in the sweep, so this is about WHERE it")
        print("      ran, not about the packet -- and it is a different")
        print("      finding from the one this boot is looking for.")
PY

echo "    --- (E) the rest of the boot ---"
python3 - "$L" <<'PY'
import re, sys
text = open(sys.argv[1], "r", errors="replace").read()
marker = "===== END PREVIOUS RAMOOPS ====="
if marker in text:
    text = text.split(marker, 1)[1]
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
grep -a "b540 " "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -12

echo
echo "    --- verdict ---"
printf "      b540 sweep lines:        %s   (expect 8 per measuring process)\n" "$(grep -acF 'b540 sweep ' "$L" || true)"
printf "      INIT-BIND lines:         %s   (MUST be exactly 1: once per boot)\n" "$(grep -acF 'b540 INIT-BIND' "$L" || true)"
printf "      b539 NO TARGET:          %s   (expected > 0: SpringBoard has none)\n" "$(grep -acF 'b539 NO TARGET' "$L" || true)"
printf "      arm15 ENTER lines:       %s   (a plain draw now: 8x2 per process)\n" "$(grep -acF 'arm15 drawInto ENTER' "$L" || true)"
printf "      b524 refusals:           %s   (MUST be 0; b537: 210)\n" "$(grep -acF 'holds ' "$L" | grep -acF 'too small for a' || true)"
printf "      arm verdicts with ok 1:  %s   (b538: 15, b537: 15)\n" "$(grep -a 'F4b-2a: arm ' "$L" | grep -acF -- '-> ok 1' || true)"
printf "      arm verdicts with kr:    %s   (b538: 0)\n" "$(grep -a 'F4b-2a: arm ' "$L" | grep -acF -- '-> kr' || true)"
printf "      F4 'no surface id':      %s   (b538: 15 -- allocation order, not the latch)\n" "$(grep -acF 'F4: no surface id' "$L" || true)"
# The panic count MUST exclude the previous boot's ramoops tail, which the
# capture dumps first. b539's log carries the b538 boot's 900 s cap reset in
# that block; counting it made a clean boot look like a panicking one.
printf "      panic lines (this boot): %s   (MUST be 0)\n" "$(awk '/^===== END PREVIOUS RAMOOPS =====/{f=1;next} f' "$L" | grep -acF 'panic' || true)"

echo
echo "    --- THE JOIN: (C) against (D) ---"
# (C) says what colour the arms drew; (D) says whether the bind retired before
# the first draw. b541 adds a third column the boot did not have before: the
# page at the bound address held a value planted on purpose, so "the bind
# loaded the page" now has a colour of its own.
#
# Classification is by ARM, and every distinct value is named with its count.
# b540's first version of this block knew two values and called a unanimous
# table "MIXED"; that mistake is why the shape is what it is.
python3 - "$L" <<'PY'
import re, sys

text = open(sys.argv[1], "r", errors="replace").read()
arms = re.findall(r"F4b-2a: arm (\d+) \[[^\]]*\] -> ok \d+ fences \d/4 "
                  r"changed \d+/\d+ first (0x[0-9a-f]{8})", text)
binds = re.findall(r"b540 INIT-BIND: (\d+) dwords at \d+, fences (\d)/4", text)
page = re.findall(r"b541 PAGE: kIr3MovQuarter \(0\.25, 0x40404040\) at FS "
                  r"offset (\d+) of (0x[0-9a-f]{8})", text)
retired = sum(1 for d, f in binds if f == "4")

print("      arm lines read:  %d   init binds 4/4: %d of %d"
      % (len(arms), retired, len(binds)))
if page:
    for off, phys in page:
        print("      the page was planted with 0x40404040 at offset %s of %s"
              % (off, phys))
else:
    print("      NO b541 PAGE LINE -- the planted program never went in, so")
    print("      nothing below can distinguish the page from anything else.")
if not arms:
    print()
    print("      NO ARM LINES. Nothing was measured; this boot answers nothing.")
    sys.exit(0)

per_arm = {}
for a, c in arms:
    d = per_arm.setdefault(int(a), {})
    d[c] = d.get(c, 0) + 1
stable = all(len(v) == 1 for v in per_arm.values())
print("      each arm stable across passes: %s" % ("yes" if stable else "NO"))
print()
for a in sorted(per_arm):
    for v in sorted(per_arm[a], key=lambda k: -per_arm[a][k]):
        print("        arm %-2d %s x%d" % (a, v, per_arm[a][v]))
print()

# Arms 0..13 name fo1 and must draw 0x80808080 if the NAME selects. Arm 9 and
# arm 15 name fo2. The planted value is 0x40404040 -- which is also arm 9's
# expectation, so the discriminator is the fo1 arms, never arm 9.
#
# ARM 6 IS EXCLUDED TOO, and it is not a convenience: arm 6 is the arm whose
# constant block is already zero, so it is the one arm that MUST differ if the
# constants are what changed (b539 0x0000ffff, b540 0x00000000). Grouping it
# with the others turns a working control into a false "the arms disagree" --
# which is exactly what the first run of this decoder did on b540's log.
fo1 = [a for a in per_arm if a not in (6, 9, 15)]
fo1_vals = set()
for a in fo1:
    if len(per_arm[a]) == 1:
        fo1_vals.add(next(iter(per_arm[a])))
print("      the fo1-named arms drew: %s"
      % (", ".join(sorted(fo1_vals)) if fo1_vals else "(unstable)"))
if 6 in per_arm and len(per_arm[6]) == 1:
    print("      arm 6 (zero constant block, judged on change) drew %s"
          % next(iter(per_arm[6])))
print()

if len(fo1_vals) > 1:
    print("      THE FO1 ARMS DISAGREE. Read the table above arm by arm; do not")
    print("      summarise this boot.")
else:
    v = next(iter(fo1_vals))
    if v == "0x40404040":
        print("      THE BIND LOADED THE PAGE. The fo1 arms drew the value that")
        print("      was planted at the FS offset for the bind -- 0.25, which")
        print("      exists nowhere else in this boot. So the init bind loads")
        print("      the program AT THE ADDRESS IT NAMES, and ordering was the")
        print("      reason a bind inside a draw looked inert all along.")
        print()
        print("      F4b-2a now reduces to: have the NAME decide what is in the")
        print("      page at the moment of this bind. The arm's own bind is not")
        print("      the lever -- the fetch is already cached by then.")
    elif v == "0xffff0000":
        print("      THE BIND LOADED SOMETHING THAT IS NOT THE PAGE. The fo1")
        print("      arms drew b540's value, not the 0.25 planted for the bind,")
        print("      so what the SP executes comes from somewhere other than")
        print("      the page at the FS offset. The search moves to whatever")
        print("      else carries a program into the SP -- the block-6 upload")
        print("      is the next candidate, since it is the only other copy.")
    elif v == "0x80808080":
        print("      THE NAME SELECTED, AND NOTHING WAS CACHED. The fo1 arms drew")
        print("      0.5 -- fo1's own program -- so the fetch follows the page on")
        print("      every bind and b539's 'cached per address' is wrong. That")
        print("      reopens the sweep, and it is a bigger finding than the one")
        print("      this boot was built for.")
    elif v == "0xffffffff":
        print("      NOTHING MOVED. The page write did not take, or the bind did")
        print("      not precede the fetch. Read (D) before believing anything.")
    else:
        print("      THE FO1 ARMS DREW %s -- not one of the four values this" % v)
        print("      series has produced before. That is expected if the program")
        print("      changed: (F) is the block that judges it, not this one.")
print()
if len(binds) == 0:
    print("      NO INIT BIND IN THIS LOG -- the device is running a kernel")
    print("      older than b540, so nothing above is about ordering.")
elif retired >= 1:
    print("      (D) holds: the bind retired 4/4 before the first draw, once.")
else:
    print("      (D) FAILED: the init bind did not retire. Nothing above can")
    print("      be attributed to it.")
PY

echo
echo
echo "    --- (F) THE VERDICT: did the name precede the fetch, and did it take? ---"
python3 - "$L" <<'PY'
import re, sys
from collections import Counter

text = open(sys.argv[1], "r", errors="replace").read()

# The kernel's own line: the count is how many draws had reached drawInto when
# the name arrived, taken BEFORE the selection is applied.
DEC = re.compile(r'b554 DECLARE "([^"]*)" -> prog (-?\d+), (\d+) draw\(s\) '
                 r'before this name \(named (\d+), initbound (\d+)\), '
                 r'expect ([0-9a-f]{8})')
# The plugin's side: kr is the transport, status is the refusal (b515).
PDEC = re.compile(r'b554: DECLARE "([^"]*)" -> kr (0x[0-9a-f]+) ok (\d+) '
                  r'status (0x[0-9a-f]+)')
FSL = re.compile(r'KMD: F4b-2a fs "([^"]*)" prog (\d+) where (\d+) '
                 r'expect (0x[0-9a-f]{8}) -> first (0x[0-9a-f]{8}) '
                 r'changed (\d+)/(\d+)')
DEF = re.compile(r'b552 DEFERRED BIND after (\d+) unnamed draws, prog (\d+) \[([^\]]*)\]')
INI = re.compile(r"b553 INITIAL PROG (\d+) \[([^\]]*)\] expect ([0-9a-f]{8})")

dec = DEC.findall(text)
pdec = PDEC.findall(text)

print("      --- the plugin's side ---")
if not pdec:
    print("      NO `b554: DECLARE` LINE. The device is running a bundle older")
    print("      than b554, or the plugin never reached +load.")
else:
    for name, kr, ok, st in pdec[:4]:
        print("      plugin DECLARE \"%s\" -> kr %s ok %s status %s"
              % (name, kr, ok, st))
    if len(pdec) > 4:
        print("      (%d declares in all -- one per process that loads the"
              % len(pdec))
        print("       bundle; only the first can precede the first draw)")
    # A non-zero kr on a declare means the METHOD returned an error, and IOKit
    # does not copy the structure output back on an error return -- so out.ok
    # and out.status in that line are not the kernel's answer at all. b515 paid
    # for this once; b554's own first draft returned kIOReturnError for a
    # SUCCESSFUL declare because `ok` was never set. Say it rather than let a
    # reader treat "ok 0" as a refusal.
    if any(kr != "0x0" for _, kr, _, _ in pdec):
        print("      !! a declare returned a NON-ZERO kr. On an error return IOKit")
        print("         does not copy out back, so ok/status above are zeros, not")
        print("         answers. Compare against the kernel line, which is printed")
        print("         regardless of the method's return code.")

print()
print("      --- the kernel's side, and the measurement is the count ---")
if not dec:
    print("      NO `b554 DECLARE` KERNEL LINE. Either the plugin's request never")
    print("      arrived, or this kernel has no SUB_DECLARE. Nothing below is")
    print("      about this round.")
else:
    for name, prog, n, named, bound, exp in dec[:4]:
        print("      DECLARE \"%s\" -> prog %s, %s draw(s) before this name "
              "(named %s, initbound %s), expect %s"
              % (name, prog, n, named, bound, exp))
    counts = sorted(int(d[2]) for d in dec)
    progs = sorted({d[1] for d in dec})
    print("      %d declare(s), draws-before range %d..%d, prog(s) %s"
          % (len(dec), counts[0], counts[-1], ", ".join(progs)))

if not dec:
    print()
    print("      NOT JUDGED. Without the kernel's DECLARE line there is no")
    print("      count, and the count is the whole experiment.")
    sys.exit(0)

# A REFUSAL IS NOT A RESULT ABOUT SELECTION. op2_c3_fs_declare() logs prog -1
# for a name the table does not carry, and the selection is deliberately left
# untouched in that case -- so a refused declare says nothing about whether a
# name can precede the fetch. Treating it as one would turn a typo into a
# finding, which is the failure mode this rung exists to exclude.
accepted = [d for d in dec if int(d[1]) >= 0]
refused = [d for d in dec if int(d[1]) < 0]
if refused:
    print()
    print("      %d declare(s) REFUSED BY NAME:" % len(refused))
    for name, prog, n, named, bound, exp in refused[:3]:
        print("        \"%s\" -> prog -1 at %s draw(s)" % (name, n))
if not accepted:
    print()
    print("      NOT JUDGED. Every declare this boot was refused, so nothing was")
    print("      selected and the box cannot be about a name. Fix the name in")
    print("      OP2_DECLARE_NAME (the table is ca_uber_fragment_lp0_cp0_fo0/1/2)")
    print("      before reading anything else.")
    sys.exit(0)

# The measurement is the EARLIEST ACCEPTED declare: only the first can precede
# the first draw, and a later process's declare would otherwise inflate it.
first_n = min(int(d[2]) for d in accepted)
first = [d for d in accepted if int(d[2]) == first_n][0]
first_prog = first[1]
first_name = first[0]
print()

print("      --- what the fetch then took ---")
if DEF.findall(text):
    for n, p, nm in DEF.findall(text)[:2]:
        print("      deferred bind: after %s unnamed draws, prog %s [%s]"
              % (n, p, nm))
else:
    print("      (no deferred-bind line -- the bind did not fire; read (A))")
if INI.findall(text):
    for idx, nm, exp in INI.findall(text)[:2]:
        print("      initial prog %s [%s] -- the FALLBACK was used, so the")
        print("      first draw happened before any name reached the kernel")
else:
    print("      no b553 INITIAL PROG line: the wait-for-a-name branch never")
    print("      ran, which is what a name arriving at draw 0 looks like")
print()

samples = FSL.findall(text)
if not samples:
    print("      NO `KMD: F4b-2a fs` LINES -- nothing measured.")
    sys.exit(0)
cnt = Counter(s[4] for s in samples)
for v, c in cnt.most_common():
    print("      first %s x%d" % (v, c))
print("      %d named samples" % len(samples))

# Arm 9 asks for fo2 while the rest ask for fo1. If the latch is the first
# draw, it must draw the SAME colour as the others -- a per-arm difference here
# would mean later names still move a latched program, which b551/b552 denied.
byprog = {}
for name, prog, where, exp, first, ch, tot in samples:
    byprog.setdefault(prog, Counter())[first] += 1
if len(byprog) > 1:
    print()
    print("      by selected program (the arms' own names, which arrive late):")
    for p in sorted(byprog):
        vals = ", ".join("%s x%d" % (v, c) for v, c in byprog[p].most_common(3))
        print("        prog %s -> %s" % (p, vals))
print()

vals = set(cnt)
ok_zero = (first_n == 0)
print("      --- VERDICT ---")
if vals == {"0x80808080"} and ok_zero:
    print("      THE NAME SELECTS THE PROGRAM.")
    print()
    print("      The declare reached the kernel with 0 draws behind it, and every")
    print("      sample drew 0x80808080 -- fo1's own expect, a value that has")
    print("      never been measured on this path (0xffffffff before b553,")
    print("      0x40404040 in b553). The initialiser is still index 2, so the")
    print("      grey that b553 measured was available to be inherited and was")
    print("      not: the name overrode it.")
    print()
    if len(byprog) > 1:
        print("      And the arms that asked for fo2 drew it too. The program is")
        print("      taken once, by the first draw, and no later name moves it --")
        print("      which is why the name has to be said at +load, and now is.")
    else:
        print("      (only one program was selected across the arms this boot)")
    print()
    print("      F4b-2a's mechanism is complete: the program a draw runs is the")
    print("      one its name selected. What remains is plumbing.")
elif vals == {"0x40404040"} and ok_zero:
    print("      THE NAME PRECEDED THE FETCH AND STILL DID NOT DECIDE IT.")
    print()
    print("      Zero draws behind the declare, prog 1 selected, and the box is")
    print("      still the initialiser's index 2. So the page content at the")
    print("      first draw is not what drawPrepare() writes -- something else")
    print("      puts index 2 there. The DEFERRED BIND line above says whether")
    print("      the deferral fired; that is the next thing to read.")
elif not ok_zero:
    print("      THE NAME ARRIVED AFTER %d DRAW(S)." % first_n)
    print()
    print("      So no userland declare can precede the fetch, however early it")
    print("      is made, and the selection has to come from a source that exists")
    print("      at boot rather than from the plugin. The count is the finding;")
    print("      it is measured, not inferred.")
    if vals == {"0x80808080"}:
        print()
        print("      !! BUT THE BOX IS 0x80808080. A late name cannot have")
        print("         produced that, so read the DECLARE and DEFERRED BIND")
        print("         lines together before believing either half.")
elif vals == {"0xffffffff"}:
    print("      NEITHER THE DECLARE NOR THE INITIALISER DECIDED IT.")
    print("      Index 0 is running. Read the DECLARE line: a refused name is")
    print("      printed there, by name, with prog -1.")
else:
    print("      MIXED OR UNEXPECTED. Name every value with its count before")
    print("      concluding anything:")
    for v, c in cnt.most_common():
        print("        %s x%d" % (v, c))
    print("      A mixture is not this experiment: the SP takes one program per")
    print("      boot, so two colours mean two different states were read.")
PY

echo "    THE QUESTION ANSWERED: whether a fragment name that exists BEFORE the"
echo "    first draw is the program that draw runs. The count of draws behind the"
echo "    declare is the measurement; 0x80808080 -- fo1's expect, never measured"
echo "    on this path -- would make it a yes, and it is the whole of F4b-2a."
echo
echo "    (screen: flash b554, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
