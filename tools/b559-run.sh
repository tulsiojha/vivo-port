#!/bin/bash
#
# b559: THE SAME VERTEX FLIP, MEASURED THROUGH A WINDOW THAT CAN SEE IT
#
# WHY THIS BOOT EXISTS
#
#   b558 flipped the vertex program and the log said the draw wrote nothing
#   afterwards: `changed 0/4096`, first 0xa5a5a5a5, on every post-flip sample.
#   The write-up called that "the box vanished". The panel said otherwise --
#   the box was still there -- and the panel was right.
#
#   The instrument was the problem. drawSurface() sentineled the first
#   box*box = 4096 dwords of the target, read LINEARLY. That is a 64x64 window
#   only when the target is 64 dwords wide. The sweep's target is 1242x2208 at
#   pitch 5120 = 1280 dwords per row, so the window was 3.2 ROWS: it saw the
#   box's top four rows, and the other sixty were never cleared and never
#   read. They kept the grey from a pre-flip frame, which is the box the panel
#   went on showing.
#
#   So `changed 0` did not mean "nothing rasterised". It meant "the top four
#   rows went unwritten", and every capture up to b558 -- b547 and b548
#   included -- has to be read that way.
#
# WHAT b559 CHANGES -- ONE VARIABLE: THE WINDOW
#
#   kernel   OP2GPU8916   the sentinel and the comparison now walk the box's
#                         real footprint: box dwords per row for box rows, at
#                         the surface's own pitch. Same 4096 dwords, the right
#                         sixty-four rows. drawInto gathers that footprint into
#                         a compact array, so every downstream loop is
#                         unchanged and the control draw -- whose target IS 64
#                         dwords wide -- reads bit-for-bit what it read before.
#            OP2GPU8916   a one-shot line says which window produced the
#                         numbers: "b559 WINDOW 64x64 at stride 1280 = 80704
#                         dwords from the base; b515 read 4096 LINEARLY =
#                         3.20 rows here".
#            OP2GPU8916   the flip is UNCHANGED from b558: from arm draw 61 the
#                         shared page gets kIr3CopyConst and VS_CTRL0 carries
#                         CACHE + CACHEINVALID. The experiment is the same; the
#                         instrument is the variable.
#   plugin   UNCHANGED.
#
# WHAT EACH OUTCOME MEANS (pre-registered)
#
#   before = changed 4096/4096, after = changed 0/4096
#       The window now covers the box, so a full box must read 4096/4096 and
#       a box that is not drawn must read 0. That is the clean pair, and it
#       confirms the correction as well as the flip: the vertex stage
#       refetched, and the reason b558's panel disagreed was the window.
#
#   before = changed 256/4096
#       THE STRIDED WINDOW DID NOT RUN -- 256 is the old 3.2-row reading, so
#       the image is b558's or the stride never left the default. NOT JUDGED
#       about the flip; read the WINDOW line first.
#
#   before = 4096/4096, after = 4096/4096 (same colour)
#       The vertex stage did NOT refetch despite the pair, with the window now
#       able to see it. That is a stronger null than b558 could produce.
#
#   VS readback does NOT show the pair
#       NOT JUDGED -- the mode never reached the SP.
#
# THE POINT OF THE PANEL THIS TIME
#
#   With the whole footprint sentineled, the sentinel is what the screen shows
#   over the box's area after the flip: 0xa5a5a5a5, a LIGHT grey, 64x64 of it.
#   That is a visible change from the box's 0x80808080 even after compositing,
#   and unlike b558 it is a change the panel can actually adjudicate. If the
#   panel still shows the old box and the log says 0/4096 over the whole
#   footprint, then the surface being measured is not the one on screen, and
#   that is a different finding altogether.
#
TAG="${1:-b559}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b559-b1.img"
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
             "b559 VS FLIP at arm draw %u (after %u)" \
             "b559 VS FLIP REFUSED at arm draw %u" \
             "b559 WINDOW %ux%u at stride %u" \
             "b515 read %u LINEARLY" \
             "too small for a %u box at stride %u" \
             "b558 FLIP BIND at arm draw %u" \
             "b558 VSCTRL0 readback 0x%08x" \
             "the shared page, with the VS mode pair, is in the SP's store" \
             "b555 PAGE B 0x%08x holds kIr3MovEighth" \
             "b556 CTRL0 readback 0x%08x" \
             "the pair LANDED" \
             "the pair did NOT land" \
             "the flip bind DID NOT retire" \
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
    for t in "b555 FLIP at arm draw %u (after %u)" \
             "b555 FLIP REFUSED at arm draw %u" \
             "b555 FLIP BIND at arm draw %u" \
             "b558 VS FLIP at arm draw %u (after %u)" \
             "expect the box to VANISH" \
             "b557 FLIP at arm draw %u (after %u)" \
             "page A 0x%08x REWRITTEN IN PLACE with 0.125" \
             "b557 REWRITE REFUSED at arm draw %u" \
             "page A, rewritten, is in the SP's store" \
             "b556 MODE CACHE|CACHEINVALID from this arm on" \
             "b548 FS PROG kIr3FsPad2XY" \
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
    # b555 -- PAGE B'S PROGRAM IS A DATA ARRAY, so `strings` cannot see it.
    # The first two dwords (0.125, mov r0.x) are the build's fingerprint: a
    # stale image carries no 0x3e000000 anywhere and this fails.
    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); n=struct.pack("<2I",0x3e000000,0x20444000); sys.exit(0 if n in d else 1)' "$img"; then
        echo "!! $img does not carry kIr3MovEighth (0.125) -- the build did not"
        echo "   take, or this is b554's image. Do NOT flash it."
        bad=1
    fi
    # b558 -- BOTH ENDS OF THE SWITCH ARE DATA ARRAYS, so `strings` cannot see
    # either of them. The experiment IS the choice between these two ten-dword
    # programs, so an image that carries only one of them cannot run it: the
    # pre-flip draws would have no program, or the post-flip draws would have
    # the same one and the boot would be a guaranteed null.
    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); cc=struct.pack("<10I",0x00000000,0x20244000,0x00000001,0x20244001,0x00000002,0x20244002,0x00000003,0x20244003,0x00000000,0x03000000); fv=struct.pack("<10I",0x00000004,0x20044000,0x00000005,0x20044001,0x00000002,0x20244002,0x00000003,0x20244003,0x00000000,0x03000000); sys.exit(0 if (cc in d and fv in d) else 1)' "$img"; then
        echo "!! $img does not carry BOTH kIr3CopyConst and kIr3FetchVertex."
        echo "   One end of the switch is missing, so this boot cannot separate"
        echo "   the two vertex programs. Do NOT flash it."
        bad=1
    fi
    for t in "b476 parts %u" "b527 PIPE at %u" "b529 WRAP PIPE"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still contains the deleted pad string \"$t\"."; bad=1
        fi
    done
    return $bad
}

echo "=== b559: the same vertex flip, through a window that can see it ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight (kernel-only round): the b559 VS FLIP / VSCTRL0 readback"
echo "               strings are IN, both vertex programs are IN as bytes, b557's"
echo "               rewrite strings are ABSENT (proved, not assumed), cpus=2 +"
echo "               metal=2, op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
# b559 CHANGES THE KERNEL ONLY. The plugin is the bundle b554 measured, and the
# system partition on the device is the one b554's full flash wrote (183 s, 40
# OKAY, capture 700 s), so a sparse system flash would buy nothing and would
# risk a partial partition for a change it does not carry. The rootfs is still
# CHECKED below -- a kernel that flips a vertex program against a bundle that
# never draws would produce a flip line with no arm table behind it.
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
echo "    rootfs: the b554 bundle is present (the plugin that declares + sweeps)"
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

echo "=== boot: flash b559, live capture ${LIVE_SECS}s ==="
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
# b558 -- A LINE THAT DID NOT PARSE IS NOT A DRAW THAT DID NOT HAPPEN. The
# serial console interleaves writers, so an arm line can arrive with another
# line printed through it ("arm 4 [shOre2 S BpMaSgGe..."). Count those
# separately: the sweep completed, and the sample is unrecoverable rather than
# missing. Reporting 119 of 120 without saying which kind of 119 it is would
# make a log artefact look like a lost draw.
allarm = len(re.findall(r"F4b-2a: arm \d+ \[", text))
parsed = sum(len(v) for v in table.values())
unparsed = allarm - parsed
if unparsed > 0:
    print("      arm lines that did NOT parse: %d of %d (console interleaving)"
          % (unparsed, allarm))
    print("      The draw happened and retired; its line arrived with another")
    print("      line printed through it, so its sample is UNRECOVERABLE, not")
    print("      missing. Read the neighbouring passes for that arm.")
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
echo "    --- (D) the two binds: the init one, and the flip's ---"
python3 - "$L" <<'PY'
import re, sys
from collections import Counter

text = open(sys.argv[1], "r", errors="replace").read()

INIT = re.compile(r"b540 INIT-BIND: (\d+) dwords at (\d+), fences (\d)/4, wrap (\d+)")
FIRST = re.compile(r"b540 INIT-BIND STEP 1: room for (\d+) dwords, wptr (\d+) rptr "
                   r"(\d+), first draw is \((\w+)\)")
FLIPB = re.compile(r"b558 FLIP BIND at arm draw (\d+): OBJ_START 0x([0-9a-f]{8}), "
                   r"(\d+) dwords at (\d+), fences (\d)/4, wrap (\d+)")
FLIP = re.compile(r"b559 VS FLIP at arm draw (\d+) \(after (\d+)\): shared page "
                  r"0x([0-9a-f]{8})")
PAGEB = re.compile(r"b555 PAGE B 0x([0-9a-f]{8}) holds kIr3MovEighth 0\.125 "
                   r"\(dwords ([0-9a-f]{8}) ([0-9a-f]{8})\), page A 0x([0-9a-f]{8})")
REFUSED = re.compile(r"b559 VS FLIP REFUSED at arm draw (\d+)")

pb = PAGEB.findall(text)
print("      PAGE B -- NOT PART OF THIS BOOT, and its absence is not a failure:")
if pb:
    phys, d0, d1, pa = pb[0]
    print("        0x%s still holds %s %s (0.125 = mov r0.x), page A 0x%s"
          % (phys, d0, d1, pa))
    print("        It is allocated and written at init as it has been since b555,")
    print("        and NOTHING declares it this boot: b558 changes the program,")
    print("        not the address. If the shared page below differs from it, the")
    print("        difference is not page B's doing.")
else:
    print("        no page B line in this capture. b558 does not use page B -- it")
    print("        changes the program under the address the stage already names")
    print("        -- so this is expected and says nothing about the experiment.")

fl = FLIP.findall(text)
print()
print("      THE FLIP:")
if fl:
    n, after, addr = fl[0]
    print("        set at arm draw %s (threshold %s): the shared page 0x%s"
          % (n, after, addr))
    print("        gets kIr3CopyConst instead of kIr3FetchVertex, and the flip")
    print("        bind carries VS_CTRL0 = CACHE + CACHEINVALID. NO ADDRESS")
    print("        MOVES -- b557 established that the bind's address governs, so")
    print("        the flip declares the page the stage already names.")
else:
    print("        NEVER FIRED. The vertex program was not changed, so this boot")
    print("        answers nothing about the VS; read the refusal line above.")
rf = REFUSED.findall(text)
if rf:
    print("        REFUSED at arm draw %s: no shared page (phys 0), so the")
    print("        vertex program is the same on both sides of the threshold." % rf[0])

print()
# b559 -- WHICH WINDOW PRODUCED THESE NUMBERS. A boot whose window is still
# 3.2 rows reads 256 before the flip and 0 after it, which is exactly what
# b558 read -- so without this line a stale image would be indistinguishable
# from a result.
WIN = re.compile(r"b559 WINDOW (\d+)x(\d+) at stride (\d+) = (\d+) dwords "
                 r"from the base; b515 read (\d+) LINEARLY = (\d+)\.(\d+) rows")
wn = WIN.findall(text)
print()
print("      THE WINDOW -- what the sentinel actually covered:")
if wn:
    bw, bh, stride, foot, old, whole, frac = wn[0]
    print("        %sx%s at stride %s = %s dwords from the base" % (bw, bh, stride, foot))
    print("        b515's linear window was %s dwords = %s.%s rows here" % (old, whole, frac))
    if int(stride) == 64:
        print("        STRIDE 64: this is the control geometry, not the surface.")
        print("        The surface draw did not run with its own pitch.")
    else:
        print("        THE WINDOW IS STRIDED and covers the box's real footprint,")
        print("        so `changed 4096/4096` is a full box and `0/4096` is none.")
else:
    print("        NO WINDOW LINE. The image predates b559, so every `changed`")
    print("        below is the old 3.2-row reading and cannot see the box.")

print()
print("      THE FS MODE, WHICH MUST NOT HAVE MOVED THIS BOOT:")
print("        gOP2FsCacheInv stays false, so FS_CTRL0 keeps BUFFER for every")
print("        draw -- the fragment program is NOT part of this experiment. A")
print("        colour that moves would be a different variable changing, and")
print("        the paired table in the verdict could not be read as geometry.")

print()
print("      THE WRITERS OF SP_FS_OBJ_START IN A DRAWING SUBMISSION:")
print("        two -- the bind, and the eight slots' own re-bind. b557 measured")
print("        that the BIND's address governs and the re-bind's is inert, so")
print("        the table below is a check on the address NOT moving, not a")
print("        second instrument. Both must carry the shared page.")

fb = FLIPB.findall(text)
print()
print("      THE FLIP'S OWN BIND:")
if fb:
    for n, addr, dw, start, fences, wrap in fb:
        print("        arm draw %s: %s dwords at %s, OBJ_START 0x%s, "
              "fences %s/4, wrap %s" % (n, dw, start, addr, fences, wrap))
    print()
    if all(f[4] == "4" for f in fb):
        print("        IT RETIRED 4/4. The VS mode pair is in the SP's store")
        print("        before the next draw, so a null in the table is about the")
        print("        vertex stage's fetch, not about a submission that never")
        print("        ran.")
    else:
        print("        IT DID NOT RETIRE. The draws may still declare page B,")
        print("        but nothing loaded it -- read (C) for whether they wrote.")
else:
    print("        NONE. Either the flip never fired or the ring was full at")
    print("        that moment; the ring-full line says which.")

# b558 -- THE MODE BITS, ON THE VERTEX STAGE. This section exists because a
# null is only about the vertex fetch if the pair reached SP_VS_CTRL_REG0: the
# readback separates "the write was ignored" from "the write arrived and the
# vertex stage did not refetch".
MODE_RB = re.compile(r"b558 VSCTRL0 readback 0x([0-9a-f]{8}): instrbuffer (\w+) "
                     r"\(bit1=(\d+)\) cacheinvalid bit2=(\d+) -- (.*)")
FS_RB = re.compile(r"b556 CTRL0 readback 0x([0-9a-f]{8}): instrbuffer (\w+) "
                   r"\(bit1=(\d+)\) cacheinvalid bit2=(\d+) -- (.*)")
mr = MODE_RB.findall(text)
fr = FS_RB.findall(text)
print()
print("      THE MODE BITS -- VS: CACHE (bit 1 clear) + CACHEINVALID (bit 2):")
if mr:
    for val, ib, b1, b2, tail in mr:
        print("        VS register readback 0x%s: %s, bit1=%s bit2=%s -- %s"
              % (val, ib, b1, b2, tail.strip()))
    if all(b1 == "0" and b2 == "1" for _, _, b1, b2, _ in mr):
        print()
        print("        THE PAIR IS IN THE VS REGISTER. A null below is therefore")
        print("        a statement about the vertex stage's FETCH, not about the")
        print("        write -- which is the distinction b555 could not make.")
    else:
        print()
        print("        THE PAIR IS NOT IN THE VS REGISTER. Whatever the geometry")
        print("        below says, the mode did not reach the vertex stage.")
else:
    print("        NO VS READBACK LINE. The flip bind did not reach its own")
    print("        read, so whether the VS mode landed is unknown.")
print()
print("      THE CONTROL -- THE FS REGISTER, WHICH MUST NOT HAVE MOVED:")
if fr:
    for val, ib, b1, b2, tail in fr:
        print("        FS register readback 0x%s: %s, bit1=%s bit2=%s -- %s"
              % (val, ib, b1, b2, tail.strip()))
    if all(b1 == "1" and b2 == "0" for _, _, b1, b2, _ in fr):
        print()
        print("        FS IS STILL BUFFER, AS INTENDED. gOP2FsCacheInv is false")
        print("        this boot, so the fragment program is not part of the")
        print("        experiment and the colour must not move. The kernel's own")
        print("        wording for this is \"the pair did NOT land\" -- on the FS")
        print("        line that is CORRECT here, and reading it as a failure")
        print("        would be reading the control as the test.")
    else:
        print()
        print("        THE FS MODE MOVED TOO. Two variables changed, so a change")
        print("        in colour or geometry cannot be attributed to the vertex")
        print("        program. Read the paired table with that in mind.")
else:
    print("        NO FS READBACK LINE -- the flip bind did not reach it.")

# b557 -- THE EIGHT SLOTS THAT RE-BIND THEMSELVES. Before the flip they name
# arm 3's page; after it they must name the SAME page, or the "after" column
# would be a mixture of two addresses and the paired table could not be read.
# b557 measured that these writes are inert -- the bind's address governs --
# so this is a check that nothing moved, not a second instrument.
RB = re.compile(r"FS re-bind \(arm (\d+)\) objoff 0x([0-9a-f]{8}) objstart "
                r"0x([0-9a-f]{8})")
# Split the capture at the flip line ONCE. Many of these lines are byte
# identical across passes, so anything that locates a line by its text would
# always find the first copy and classify it wrongly.
_cut = text.find("b559 VS FLIP at arm draw")
_pre, _post = (text[:_cut], text[_cut:]) if _cut >= 0 else (text, "")
rb_before, rb_after = RB.findall(_pre), RB.findall(_post)
print()
print("      THE SELF-RE-BINDING SLOTS (5, 7, 8, 9, 10-13), writer side:")
for tag, rows in (("before the flip", rb_before), ("after the flip", rb_after)):
    if not rows:
        print("        %-15s none" % tag)
        continue
    c = Counter(r[2] for r in rows)
    print("        %-15s %d lines, objstart %s"
          % (tag, len(rows), ", ".join("0x%s x%d" % (a, n) for a, n in c.most_common())))

init = INIT.findall(text)
f1 = FIRST.findall(text)
print()
print("      THE INIT BIND (unchanged from b552/b554, the control):")
if f1:
    need, wptr, rptr, what = f1[0]
    print("        preceded a (%s) draw at wptr %s rptr %s" % (what, wptr, rptr))
for dw, start, fences, wrap in init:
    print("        %s dwords at %s, fences %s/4, wrap %s" % (dw, start, fences, wrap))
if not init:
    print("        NEVER REPORTED -- no drawInto ran at all.")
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
python3 - "$L" <<'PY'
import re, sys
from collections import Counter, defaultdict

text = open(sys.argv[1], "r", errors="replace").read()

ARM = re.compile(r"F4b-2a: arm (\d+) \[[^\]]*\] -> ok (\d+) fences (\d)/4 "
                 r"changed (\d+)/\d+ first 0x([0-9a-f]{8})")
FLIP = re.compile(r"b559 VS FLIP at arm draw (\d+) \(after (\d+)\)")
FLIPB = re.compile(r"b558 FLIP BIND at arm draw (\d+): OBJ_START 0x([0-9a-f]{8}), "
                   r"(\d+) dwords at (\d+), fences (\d)/4")
PAGEB = re.compile(r"b555 PAGE B 0x([0-9a-f]{8}) holds")
REFUSED = re.compile(r"b559 VS FLIP REFUSED at arm draw (\d+)")
# b547/b548 measured what "the vertex stage ran kIr3CopyConst" looks like on
# this pipe: nothing rasterises, so not one dword of the 4096 changes and the
# first dword is still the untouched sentinel.
COLLAPSED = {"0xa5a5a5a5"}
MODE_RB = re.compile(r"b558 VSCTRL0 readback 0x([0-9a-f]{8}): instrbuffer (\w+) "
                     r"\(bit1=(\d+)\) cacheinvalid bit2=(\d+) -- (.*)")

before, after = defaultdict(list), defaultdict(list)
moderb = []
flip = None
flipb = []
pageb = None
refused = None
flipped = False

for line in text.splitlines():
    if not flipped:
        m = FLIP.search(line)
        if m:
            flip = m.groups()
            flipped = True
            continue
    m = ARM.search(line)
    if m:
        rec = ("0x" + m.group(5), m.group(2), m.group(3), int(m.group(4)))
        (after if flipped else before)[int(m.group(1))].append(rec)
        continue
    m = FLIPB.search(line)
    if m:
        flipb.append(m.groups())
        continue
    m = PAGEB.search(line)
    if m and pageb is None:
        pageb = m.group(1)
        continue
    m = REFUSED.search(line)
    if m and refused is None:
        refused = m.group(1)
        continue
    m = MODE_RB.search(line)
    if m:
        moderb.append(m.groups())


def fmt(rows):
    if not rows:
        return "(none)"
    c = Counter(r[0] for r in rows)
    return " ".join("%s x%d" % (v, n) for v, n in c.most_common())


nb = sum(len(v) for v in before.values())
na = sum(len(v) for v in after.values())

print("      samples before the flip: %d   after: %d" % (nb, na))
print()
print("      THE PAIRED TABLE -- the same arm on each side of the flip")
print("      arm   before (VS = kIr3FetchVertex)  after (VS = kIr3CopyConst)")
for a in sorted(set(before) | set(after)):
    print("      %-3d   %-30s %s" % (a, fmt(before[a]), fmt(after[a])))
print()

# b558 -- changed 0 IS THE PREDICTION HERE, not a failure. In b557 a sample
# that changed no dword was a draw that never happened; on this boot a sample
# that changes no dword is the box VANISHING because the clip position
# collapsed. So the two counts are kept apart: a refusal (ok != 1) is not a
# measurement, and zero-changed is a RESULT to be classified, not discarded.
nondraw_after = [r for v in after.values() for r in v if r[1] != "1"]
zero_after = [r for v in after.values() for r in v if r[3] == 0]
print("      after-samples refused (not measurements): %d" % len(nondraw_after))
print("      after-samples that changed NO dword (box vanished): %d of %d"
      % (len(zero_after), na))

bv = {r[0] for v in before.values() for r in v}
av = {r[0] for v in after.values() for r in v}
bc = {r[3] for v in before.values() for r in v}
print("      values before: %s" % (", ".join(sorted(bv)) or "(none)"))
print("      values after:  %s" % (", ".join(sorted(av)) or "(none)"))
print("      changed before: %s   (4096 = the whole box, 256 = the old 3.2-row window)"
      % (", ".join(str(c) for c in sorted(bc)) or "(none)"))
print()
print("      --- VERDICT ---")

if not before and not after:
    print("      NO ARM LINES. Nothing was measured; this boot answers nothing.")
elif flip is None:
    total = nb + na
    print("      THE FLIP NEVER FIRED.")
    if refused:
        print("      It was refused at arm draw %s for want of a shared page, so" % refused)
        print("      the vertex program was never changed: this is a build or")
        print("      allocation failure, not a measurement.")
    elif total >= 61:
        print("      %d arm draws reached the kernel and not one printed a flip"
              % total)
        print("      line. A kernel that HAS the flip prints it at arm draw 61, so")
        print("      this log is from a build without it (b558 or earlier) -- NOT")
        print("      from a sweep that stopped early.")
    else:
        print("      Only %d arm draws reached the kernel, fewer than the 61 the"
              % total)
        print("      flip needs, so the sweep stopped early. Read (C) for where.")
elif nb == 0:
    print("      NO SAMPLE PRECEDED THE FLIP, so this boot has no baseline of")
    print("      its own. NOT JUDGED: the comparison is paired by construction,")
    print("      and half of the pair is missing.")
elif na == 0:
    print("      THE FLIP FIRED AT ARM DRAW %s AND NO SAMPLE FOLLOWED IT."
          % flip[0])
    print("      The sweep ended at or before the flip, so nothing exists on the")
    print("      far side to compare. NOT JUDGED, and not a null.")
elif not flipb:
    print("      THE FLIP FIRED BUT ITS BIND NEVER REPORTED.")
    print("      The drawing submission may still have carried the VS mode pair;")
    print("      read (D) for the ring-full line before reading the table above.")
elif any(f[4] != "4" for f in flipb):
    print("      THE FLIP'S BIND DID NOT RETIRE (fences %s/4)." % flipb[0][4])
    print("      The instrument failed, not the hypothesis: b556 and b557 retired")
    print("      this exact submission 4/4 on every attempt. The table above is")
    print("      then 'what a draw under an unchanged VS mode produces', which is")
    print("      not the question this boot asked.")
elif nondraw_after:
    print("      THE DRAWS AFTER THE FLIP DID NOT ALL DRAW.")
    print("      %d of %d after-samples were refused, so the table above mixes"
          % (len(nondraw_after), na))
    print("      refusals with measurements and cannot be read as geometry.")
elif bc and max(bc) < 4096:
    print("      THE STRIDED WINDOW DID NOT RUN -- NOT JUDGED.")
    print()
    print("      The best pre-flip reading is %d changed dwords, and a window"
          % max(bc))
    print("      that covers the whole 64x64 box must read 4096 for a box that")
    print("      is drawn. %d is the old 3.2-row reading, so this image is"
          % max(bc))
    print("      b558's or the stride never left the default. Read the WINDOW")
    print("      line in (D): it prints the stride and the footprint the boot")
    print("      actually used.")
elif av and av <= COLLAPSED and len(zero_after) == na:
    print("      THE VERTEX STAGE REFETCHED -- SP_VS_CTRL_REG0's pair does for")
    print("      the vertex stage what SP_FS_CTRL_REG0's does for the fragment")
    print("      stage.")
    print()
    print("      Before the flip every arm wrote the whole box (%s changed of"
          % ", ".join(str(c) for c in sorted(bc)))
    print("      4096); after it every one of the %d post-flip samples changed" % na)
    print("      NO dword and read first %s, the untouched sentinel." % ", ".join(sorted(av)))
    print("      The window now covers the box's real footprint, so this is not")
    print("      b558's 4-row reading: the draw stopped covering the whole")
    print("      64x64 area, and the vertex program is what draws it.")
    print()
    print("      The address did not move: the flip bind declared the shared page")
    print("      the stage already names, and (D) shows it. So the driver rule is")
    print("      the same for both stages, and it is now measured on both: write")
    print("      the program where the stage is looking, declare CACHE +")
    print("      CACHEINVALID, draw. F5's geometry test -- move one vertex")
    print("      component by +64.00 and watch the edge move -- now has a window")
    print("      that can see the edge it is measuring.")
elif av == bv and len(zero_after) == 0 and any(
        b1 == "0" and b2 == "1" for _, _, b1, b2, _ in moderb):
    print("      THE VERTEX STAGE DID NOT REFETCH DESPITE THE PAIR.")
    print()
    print("      The VS register read back CACHE + CACHEINVALID (see (D)), the")
    print("      shared page was rewritten with kIr3CopyConst at arm draw %s, and"
          % (flip[0] if flip else "?"))
    print("      all %d post-flip samples still drew %s with the box intact."
          % (na, ", ".join(sorted(av))))
    print()
    print("      That is a real asymmetry between the two stages, not a failed")
    print("      instrument: the fragment stage's copy is droppable by this pair")
    print("      and the vertex stage's is not. A driver would then have to")
    print("      re-bind or re-issue for a new vertex program instead of")
    print("      rewriting the page. Do not write this up as b556's rule applied")
    print("      twice -- the reference gives the two stages the same field, and")
    print("      this boot would be the measurement that says the part disagrees.")
elif av == bv and len(zero_after) == 0 and moderb:
    print("      NOT JUDGED -- THE VS MODE NEVER REACHED THE SP.")
    print()
    print("      The VS register read back %s, not CACHE + CACHEINVALID, so this"
          % (" / ".join("0x" + r[0] for r in moderb)))
    print("      boot did not test the vertex fetch. The geometry above is a")
    print("      pre-flip repeat and says nothing about the vertex stage.")
elif av == bv and len(zero_after) == 0:
    print("      NOT JUDGED -- NO VS READBACK LINE.")
    print()
    print("      The flip bind never reached its own VS register read, so whether")
    print("      the mode landed is unknown and a null here is ambiguous.")
elif av - bv:
    print("      A THIRD VALUE -- name it before concluding.")
    print()
    print("      before: %s" % ", ".join(sorted(bv)))
    print("      after:  %s" % ", ".join(sorted(av)))
    print()
    print("      Neither the box this port has drawn all along nor the collapse")
    print("      b547/b548 measured. Read the paired table arm by arm before")
    print("      writing it down: a value that appears on only some arms is a")
    print("      partial refetch, which is its own finding.")
else:
    print("      MIXED -- do not summarise this boot.")
    print("      before: %s" % ", ".join(sorted(bv)))
    print("      after:  %s" % ", ".join(sorted(av)))
    print("      %d of %d after-samples changed no dword and %d did; a split"
          % (len(zero_after), na, na - len(zero_after)))
    print("      means the refetch reached some arms and not others. Read the")
    print("      paired table above before writing anything down.")

PY

echo "    THE QUESTION ANSWERED: whether SP_VS_CTRL_REG0's CACHE + CACHEINVALID"
echo "    pair makes the VERTEX stage refetch a program written under the address"
echo "    it already names. b556/b557 answered it for the fragment stage only;"
echo "    this boot changes the vertex program and leaves the fragment one alone,"
echo "    so a box that vanishes is the vertex stage and nothing else. The"
echo "    answer decides whether a driver can change a process's vertex program"
echo "    mid-run, which is what F5's geometry test needs."
echo
echo "    (screen: flash b559, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
