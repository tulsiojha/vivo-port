#!/bin/bash
#
# b550: THE REGISTER FINALLY NAMES THE PAGE THE FRAGMENT STAGE'S BYTES ARE IN
#
# THE DEFECT THIS FIXES (docs/11 7.53, and nobody had fixed it)
#
#   drawPrepare() writes SP_FS_OBJ_START = fShaderFsPhys -- the FS's own page.
#   op2_c3_shader_bind() runs AFTER it and overwrites that same register with
#   the SHARED page. So every boot from b343 on declared the shared page to
#   the fragment stage, and the FS's own page was filled and never named.
#   b543 and b548 both changed that page and measured a null about a register
#   that had already been overwritten. The nulls were about nothing.
#
# WHAT IS LEFT, AND WHY THIS IS THE LAST ADDRESS
#
#   b549 wrote the padded program at shared + 1000 -- the bind's own
#   declaration (SHADEROBJOFFSET 123, entry +2) -- and the output did not move
#   by one value. So: FS page, block-6 upload, bind upload, shared +984,
#   shared +1000 are ALL excluded. What was never tried is declaring the page
#   the FS's bytes are actually in. That is this boot, and it is one register
#   plus one offset field.
#
# WHAT b550 CHANGES -- ONE REGISTER, ONE FIELD
#
#   fsObjStart = fShaderFsPhys (published as gOP2ShaderFsPhys, because
#   op2_c3_shader_bind is a static free function and cannot read the member),
#   and fsObjOff = 0 instead of 123. The program, the page contents, the
#   shared page, the vertex stage, the constants and the box are all b549's.
#
# THE THREE ANSWERS
#
#   B,G near 0.25 and 0.5 with R,A still the patchwork
#       the register is honoured and the fragment stage has been executing
#       the shared page all along. F4b-2a is then down to the NAME.
#   unchanged 0xffbf??00, B/G still 00/ff
#       the FS's address register is inert and the fragment stage is not
#       addressable at all -- far stronger than any null so far.
#   no box
#       should not happen: nothing the vertex stage reads was touched. If it
#       does, this boot is not b550.
#
# AND THE PREDICTION IS A PAIR, NOT TWO BYTES. c0 is (0.25, 0.5, 0.75, 1.0).
#   0.25 is 0x40 rounded and 0x3f truncated; 0.5 is 0x80 and 0x7f. 0.75 is
#   0xbf BOTH ways -- which is the only value we have ever seen, so the data
#   cannot pick the rule. Either pair is a yes; a MIXTURE of the two is not
#   this program and must be reported as such.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b550}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b550-b1.img"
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

echo "=== b550: the bind declares the FS's own page ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight (kernel CHANGED this round): the b550 FS OBJ_START string"
echo "               is IN and the b549 SHARED one is ABSENT, the Pad2XY array"
echo "               is IN, b541's page plant is ABSENT, b540 INIT-BIND"
echo "               present, cpus=2 + metal=2, op2_gpu=2047, SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-0}"
# b541 changes the KERNEL ONLY -- the plugin is byte-for-byte b540's -- so the
# rootfs flash is optional. It is only optional because b540 flashed it in
# full: a sparse or aborted flash leaves the partition corrupt, and the checks
# below still prove the rootfs carries the b540 bundle before anything runs.
if [[ "$SKIP_ROOTFS" == "1" ]]; then
    echo "    SKIP_ROOTFS=1: kernel-only round, the system partition is left alone"
fi
for s in "b540 sweep %u/%u" "b539 box target: surface %u from a %lux%lu" \
         "b539 NO TARGET" "PLAIN DRAW, AFTER THE INIT BIND (b540)" \
         "F4b-2a: arm %u" "REFUSED BY NAME (correct)"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b540 bundle (no \"$s\")."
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
echo "    rootfs: b540 bundle present (b541 does not change the plugin)"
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

echo "=== boot: flash b550, live capture ${LIVE_SECS}s ==="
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
echo "    --- (F) THE VERDICT: did the register name the page, and at what colour? ---"
python3 - "$L" <<'PY'
import re, sys

text = open(sys.argv[1], "r", errors="replace").read()


def dec(v):
    return [(v >> s) & 0xff for s in (0, 8, 16, 24)]        # B, G, R, A


print("      --- the register this boot declared ---")
# The kernel prints dwords with %08x, so there is no "0x" prefix: the 0x? on
# every hex field is optional on purpose. A pattern that demanded a prefix
# refused to judge a log that carried the line, twice (b543, b547).
OBJ = re.compile(r"b550 FS OBJ_START = (FS PAGE|SHARED \(no FS page yet\)) "
                 r"0x([0-9a-f]{8}) \(off 0\), FS page 0x([0-9a-f]{8}); "
                 r"program nop nop then r0\.x <- c0\.x "
                 r"\((?:0x)?([0-9a-f]{8}) (?:0x)?([0-9a-f]{8})\) r0\.y <- c0\.y "
                 r"\((?:0x)?([0-9a-f]{8}) (?:0x)?([0-9a-f]{8})\)")
objs = OBJ.findall(text)
label = None
if objs:
    label, declared, fspage, q0, q1, q2, q3 = objs[0]
    print("      FS OBJ_START = %s 0x%s (offset field 0)" % (label, declared))
    print("      the FS's own page is 0x%s" % fspage)
    print("      page contents: %s %s %s %s %s  (nop nop mov mov end)"
          % ("nop", "nop", "0x" + q0, "0x" + q1, "0x" + q2))
    print("      so entered at instruction 2 it writes B <- c0.x and G <- c0.y,")
    print("      and leaves R and A unwritten.")
    if declared == "00000000":
        print("      !! THE DECLARED ADDRESS IS ZERO -- the SP would fetch from")
        print("         0 and this boot measures nothing. Read the guard below.")
    elif label.startswith("SHARED"):
        print("      !! THE GUARD FIRED: fShaderFsPhys was 0, so the bind fell")
        print("         back to the SHARED page. drawPrepare never allocated the")
        print("         FS page on this boot, and the register was NOT named.")
    elif declared != fspage:
        print("      !! THE DECLARED ADDRESS IS NOT THE FS PAGE (%s vs %s)."
              % (declared, fspage))
else:
    print("      NO b550 LINE. The device is running a kernel older than b550;")
    print("      nothing below is about this round.")

const = re.findall(r"b542 CONST c0 (0x[0-9a-f]{8}) (0x[0-9a-f]{8}) "
                   r"(0x[0-9a-f]{8}) (0x[0-9a-f]{8}) c1\.x (0x[0-9a-f]{8})", text)
if const:
    print("      constants c0 = %s  c1.x = %s  (must be b542's)"
          % (" ".join(const[0][:4]), const[0][4]))
else:
    print("      !! NO b542 CONST LINE -- the constants may have moved too.")
print()

rows = re.findall(r"F4b: (\w[\w ]*?) histogram: (\d+) distinct in (\d+) changed "
                  r"dwords -- (.*)", text)


def parse(rest):
    vals = {}
    for v, n in re.findall(r"(0x[0-9a-f]{8}) x(\d+)", rest):
        if int(n):
            vals[int(v, 16)] = int(n)
    m = re.search(r"other (\d+)", rest)
    return vals, int(m.group(1)) if m else 0


def table(kind):
    sub = [r for r in rows if r[0] == kind]
    if not sub:
        print("      NO %s HISTOGRAM in this log." % kind.upper())
        return None
    vals, other = parse(sub[0][3])
    print("      --- %s, first of %d lines ---" % (kind, len(sub)))
    for v in sorted(vals, key=lambda q: -vals[q]):
        b, g, r, a = dec(v)
        print("        0x%08x x%-4d  B=%02x G=%02x R=%02x A=%02x"
              % (v, vals[v], b, g, r, a))
    print("        other %d        (%d dwords in all)"
          % (other, sum(vals.values()) + other))
    return vals, other


st = table("surface")
ft = table("b532 fill")
if st is None:
    print("      NO SURFACE HISTOGRAM -- nothing to judge.")
    sys.exit(0)
sv, other_s = st
fv, other_f = (ft if ft else (None, 0))
total_s = sum(sv.values()) + other_s
print()

Rs = sorted({dec(v)[2] for v in sv})
As = sorted({dec(v)[3] for v in sv})
Bs = sorted({dec(v)[0] for v in sv})
Gs = sorted({dec(v)[1] for v in sv})
print("      R across the enumerated values: %s"
      % (" ".join("0x%02x" % r for r in Rs) or "(none)"))
print("      A %s" % (" ".join("0x%02x" % a for a in As) or "(none)"))
print("      B %s / G %s" % (" ".join("0x%02x" % b for b in Bs) or "(none)",
                            " ".join("0x%02x" % g for g in Gs) or "(none)"))
print("      unenumerated: %d of %d dwords (%.0f%%)"
      % (other_s, total_s, 100.0 * other_s / max(1, total_s)))
print()

# A verdict on a boot whose register was never named is not a verdict. Both of
# these are pre-registered refusals, not nulls: the guard firing means the
# experiment did not run, which is a fact about the plumbing, not the SP.
if not objs:
    print("      NOT JUDGED. No b550 line, so this kernel never printed the")
    print("      register it declared and the table belongs to another build.")
    sys.exit(0)
if label.startswith("SHARED") or declared == "00000000":
    print("      NOT JUDGED. The register did not name the FS's own page on this")
    print("      boot (see above), so whatever the box holds, it is not evidence")
    print("      about the fragment stage's address. Fix the guard first.")
    sys.exit(0)

nothing = (total_s == 0)
sentinel = re.findall(r"changed (\d+)/\d+ first 0xa5a5a5a5", text)
all_sentinel = bool(sentinel) and all(int(x) == 0 for x in sentinel)

# THE PREDICTION IS A PAIR. c0 = (0.25, 0.5, 0.75, 1.0); 0.25 is 0x40 rounded
# or 0x3f truncated, 0.5 is 0x80 or 0x7f, and 0.75 -- the only value this
# project has ever seen -- is 0xbf both ways. So either pair is a yes, and a
# MIXTURE is not this program.
PAIRS = {(0x3f, 0x7f): "truncated", (0x40, 0x80): "rounded"}
hit = {v for v in sv if (dec(v)[0], dec(v)[1]) in PAIRS}
miss = set(sv) - hit
rules = {PAIRS[(dec(v)[0], dec(v)[1])] for v in hit}

small_other = other_s <= max(8, total_s // 5)
patchwork = all(v in (0x00, 0xff) for v in (Bs + Gs))
same = (Rs == [0xbf] and As == [0xff] and small_other and patchwork)

if nothing:
    print("      NOTHING WAS DRAWN -- AND THAT IS NOT A NULL.")
    print("      Every histogram is 0 distinct in 0 changed dwords, and the arm")
    print("      samples read `first 0xa5a5a5a5`, the untouched sentinel%s."
          % (" (all of them)" if all_sentinel else ""))
    print("      Nothing the vertex stage reads was touched this round, so a")
    print("      collapse means this boot is NOT b550. Stop and check the image.")
elif hit and not miss and small_other and len(rules) == 1:
    print("      THE REGISTER IS HONOURED. THE FRAGMENT STAGE HAS BEEN")
    print("      EXECUTING THE SHARED PAGE ALL ALONG.")
    print()
    print("      B and G are 0.25 and 0.5 in every enumerated dword, under the")
    print("      %s rule, while R and A keep the unwritten-channel patchwork."
          % next(iter(rules)))
    print("      That is kIr3FsPad2XY entered at instruction 2, and it is the")
    print("      first table in this series that no earlier program can explain.")
    print()
    print("      So the 0xffbf??00 seen since b542 was the SHARED page's")
    print("      kIr3CopyConst entered at 2 -- the vertex program, reached")
    print("      because op2_c3_shader_bind overwrote the FS pointer after")
    print("      drawPrepare had set it. The defect and the observation are the")
    print("      same fact.")
    print()
    print("      F4b-2a is now down to the NAME: have kOp2FsProgs choose what")
    print("      is written to the FS's own page, and the rung closes.")
elif hit and not miss and len(rules) > 1:
    print("      HONOURED, BUT THE BOX MIXES THE TWO CONVERSION RULES: %s."
          % " ".join(sorted(rules)))
    print("      One program cannot do that. Name the dwords and their counts")
    print("      before concluding anything -- a mixed box is a different")
    print("      finding from either rule on its own.")
elif hit and miss:
    print("      PARTIAL: SOME DWORDS ARE 0.25/0.5 IN B AND G, OTHERS ARE NOT.")
    print("      %d of %d enumerated values match, %d do not:"
          % (len(hit), len(sv), len(miss)))
    for v in sorted(miss, key=lambda q: -sv[q]):
        b, g, r, a = dec(v)
        print("        0x%08x x%-4d  B=%02x G=%02x R=%02x A=%02x"
              % (v, sv[v], b, g, r, a))
    print("      Do NOT call this a yes. A per-pixel split is the signature of")
    print("      something other than this program running.")
elif same:
    print("      THE FS'S OWN ADDRESS REGISTER IS INERT.")
    print("      R=0xbf, A=0xff, B and G still the 00/ff patchwork: byte for byte")
    print("      b542 through b549. The register now names the page the FS's")
    print("      bytes are in, at offset 0, and the fragment stage still does not")
    print("      execute them.")
    print()
    print("      That is the strongest null in this series, because it is the")
    print("      last address the driver can name. Every copy is now excluded:")
    print("      page, block-6 upload, bind upload, shared +984, shared +1000 and")
    print("      the FS page itself. The fragment stage is not addressable by any")
    print("      register this driver writes, and F4b-2a cannot close on address.")
elif not small_other:
    print("      THE BOX IS MULTI-VALUED AND NOT AT 0.25/0.5.")
    print("      %d of %d dwords (%.0f%%) are outside the enumerated values."
          % (other_s, total_s, 100.0 * other_s / max(1, total_s)))
    print("      Something moved, but the histogram does not enumerate it, so")
    print("      this table cannot say what. Read the full histogram, not this")
    print("      summary -- b546's verdict called a 61%%-other box 'inert'.")
else:
    print("      THE OUTPUT MOVED, BUT NOT TO 0.25/0.5.")
    print("      R %s / A %s / B %s / G %s."
          % (" ".join("0x%02x" % r for r in Rs), " ".join("0x%02x" % a for a in As),
             " ".join("0x%02x" % b for b in Bs), " ".join("0x%02x" % g for g in Gs)))
    print("      Name every value with its count; do not call it a null.")

arm = re.findall(r"F4b-2a: arm (\d+) \[([^\]]+)\] -> ok (\d+) fences (\d)/4 "
                 r"changed (\d+)/(\d+) first 0x([0-9a-f]{8})", text)
per = {}
for a, name, ok, f, ch, tot, first in arm:
    if ok == "1":
        per.setdefault(int(a), set()).add(first)
if per:
    others = sorted({v for a, s in per.items() if a not in (6, 13) for v in s})
    a6 = sorted(per.get(6, []))
    a13 = sorted(per.get(13, []))
    print()
    print("      arm 13 (the whole bind, last):       %s"
          % (", ".join(a13) if a13 else "(no sample)"))
    print("      arm 6  (zero constants, control):    %s"
          % (", ".join(a6) if a6 else "(no sample)"))
    print("      every other arm: %s" % ", ".join(others))
    if len(others) == 1:
        print("      Every judged arm agrees: the program is stage-wide, and the")
        print("      NAME still does not select it.")
    elif others:
        print("      THE JUDGED ARMS DISAGREE -- name them before concluding.")

PY

echo "    THE QUESTION ANSWERED: whether the fragment stage's own address"
echo "    register can make it execute its own bytes. B,G near 0.25/0.5 with"
echo "    R,A unchanged is a yes, and F4b-2a is then down to the NAME."
echo
echo "    (screen: flash b550, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
