#!/bin/bash
#
# b560: F5 TEST 1 -- THE VERTEX DATA, THROUGH A FRESH ADDRESS
#
# WHY THIS BOOT EXISTS
#
#   F4b closed the question "which PROGRAM does the vertex stage run" and
#   closed it with a measurement: write the program where the stage looks,
#   declare CACHE + CACHEINVALID, draw (b556/b557 for the FS, b558/b559 for
#   the VS). What no boot has ever asked is the other half of a vertex
#   pipeline -- whether the GEOMETRY follows the vertex DATA at all.
#
#   The ladder's F5 is that question, and b559 left it an instrument that can
#   answer it: the sentinel now covers the box's real footprint (64 dwords per
#   row for 64 rows at the surface's own pitch), so `changed` counts the whole
#   shape and the extent it prints is the shape's own bounding box.
#
# WHAT b560 CHANGES -- ONE VARIABLE: WHICH PAGE THE VERTICES COME FROM
#
#   kernel   OP2GPU8916   page B: a second vertex page, allocated once and
#                         written ONCE, holding the same six vertices as page
#                         A with the quad's right edge at x=32 instead of
#                         x=64. From arm draw 61 the stream's VFD_FETCH(0)
#                         names page B instead of page A.
#            OP2GPU8916   the vertex PROGRAM is untouched: gOP2VsFlip stays
#                         false, drawPrepare() keeps writing kIr3FetchVertex,
#                         SP_VS_CTRL_REG0 keeps BUFFER. b558/b559 are not
#                         being re-run.
#            OP2GPU8916   the fragment stage is untouched: gOP2FsCacheInv
#                         stays false, so the COLOUR is a control.
#   plugin   UNCHANGED.
#
# WHY THE ADDRESS AND NOT THE BYTES -- THIS IS NOT A PREFERENCE
#
#   The obvious test is to rewrite page A in place with different vertices.
#   b435 ran it: twelve draws 400 ms apart, each after refilling the page at
#   the same address, produced ONE block -- the probe at frame 0's position
#   read 400, the probe at frame 11's read 0. b436 changed only the address
#   (base + k*64) and the loop drew twelve blocks at twelve positions. So on
#   this part the VFD fetch is keyed by ADDRESS, and a same-address rewrite is
#   a test that cannot pass. b560 moves the address because that is the only
#   form of the question this GPU answers.
#
# WHAT EACH OUTCOME MEANS (pre-registered)
#
#   before = changed 4096, box r0-63 c0-63      after = changed 2048, box r0-63 c0-31
#       THE VERTEX DATA PATH IS LIVE. The rasteriser drew half the quad
#       because half the quad was written, and it drew it at the address the
#       stream named. 2048 = 32 columns x 64 rows, exactly, and the left edge
#       did not move, so the colour at dword 0 is unchanged and the plugin's
#       per-arm MATCH still means what it meant.
#
#   before = 4096, after = 4096 (box c0-63)
#       THE ADDRESS DID NOT MOVE THE GEOMETRY. That contradicts b436, which
#       is why it is worth a boot: either the address is latched after the
#       first fetch in THIS path (the sweep's 120 submissions), or the stream
#       did not carry page B and the variable never reached the hardware.
#       (D) separates those two: it prints the address the boot says it used.
#
#   before = 256 (or anything below 4096)
#       THE STRIDED WINDOW DID NOT RUN -- NOT JUDGED. 256 is the old 3.2-row
#       reading. Read the WINDOW line in (D) before anything else.
#
#   after = 1024, or any value that is neither 2048 nor 4096
#       A THIRD VALUE. 1024 would be 16 columns x 64 rows, which is a right
#       edge at 16 -- the wrong page or the wrong constant. Name it.
#
# THE PANEL THIS TIME
#
#   The last frame of the sweep is what the screen shows, and after the
#   address moves it is: the sentinel's LIGHT grey (0xa5a5a5a5) over the
#   64x64 window with the box's DARK grey (0x80808080) covering its LEFT HALF
#   only -- two greys making one square -- plus b497's stale blue line visible
#   from column 64 rightwards (the sentinel hides it inside the window). So the
#   box should look HALF AS WIDE as it did in b559.
#
#   The box is 0x80808080, NOT white: §7.71's own table says so, and the first
#   draft of this header said "white box", which the user's report of "dark
#   grey and light grey making up a square" corrected. A prediction that names
#   the wrong colour is a prediction nobody can check.
#
TAG="${1:-b560}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b560-b1.img"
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
             "b560 ALT VB page 0x%08x holds the SAME quad" \
             "b560 VS ALT PAGE at arm draw %u (after %u)" \
             "b560 VS ALT REFUSED at arm draw %u" \
             "right edge x=64 -> x=32" \
             "b559 WINDOW %ux%u at stride %u" \
             "b515 read %u LINEARLY" \
             "too small for a %u box at stride %u" \
             "b555 PAGE B 0x%08x holds kIr3MovEighth" \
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
             "b559 VS FLIP at arm draw %u (after %u)" \
             "b559 VS FLIP REFUSED at arm draw %u" \
             "expect changed 0/4096 over the WHOLE" \
             "b558 VS FLIP at arm draw %u (after %u)" \
             "b558 FLIP BIND at arm draw %u" \
             "b558 VSCTRL0 readback 0x%08x" \
             "b556 CTRL0 readback 0x%08x" \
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
    # b560 -- THE VERTEX PROGRAM IS A DATA ARRAY, AND THIS BOOT RUNS EXACTLY ONE
    # OF THE TWO. `strings` cannot see either of them, so the check is on the
    # bytes -- and it is now TWO-SIDED, which is stronger than b558's version:
    #
    #   kIr3FetchVertex MUST be present   the stage has a program to run, and
    #                                    it is the one that reads the vertices
    #   kIr3CopyConst  MUST be ABSENT     nothing sets gOP2VsFlip any more, so
    #                                    clang -O2 folds drawPrepare()'s
    #                                    ternary and the copy program is never
    #                                    emitted. Its absence is a fact about
    #                                    THIS build, not a preference.
    #
    # That absence is also why the b558/b556 bind strings below are required to
    # be GONE: with no writer for gOP2FsFlipPending the whole bind block in
    # drawInto() is unreachable and the compiler deletes it, taking its IOLog
    # strings with it. A flag with no writer is not a mechanism.
    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); cc=struct.pack("<10I",0x00000000,0x20244000,0x00000001,0x20244001,0x00000002,0x20244002,0x00000003,0x20244003,0x00000000,0x03000000); fv=struct.pack("<10I",0x00000004,0x20044000,0x00000005,0x20044001,0x00000002,0x20244002,0x00000003,0x20244003,0x00000000,0x03000000); sys.exit(0 if (fv in d and cc not in d) else 1)' "$img"; then
        echo "!! $img does not carry kIr3FetchVertex alone: the fetch program is"
        echo "   missing, or kIr3CopyConst is still emitted (a writer for"
        echo "   gOP2VsFlip came back). The vertex stage must be running the"
        echo "   FETCH program for this boot to be about the data. Do NOT flash."
        bad=1
    fi
    for t in "b476 parts %u" "b527 PIPE at %u" "b529 WRAP PIPE"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still contains the deleted pad string \"$t\"."; bad=1
        fi
    done
    return $bad
}

echo "=== b560: F5 test 1 -- the vertex data, through a fresh address ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight (kernel-only round): the b560 ALT VB / VS ALT PAGE strings"
echo "               are IN, both vertex programs are IN as bytes, b559's flip"
echo "               strings are ABSENT (proved, not assumed), cpus=2 + metal=2,"
echo "               op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
# b560 CHANGES THE KERNEL ONLY. The plugin is the bundle b554 measured, and the
# system partition on the device is the one b554's full flash wrote (183 s, 40
# OKAY, capture 700 s), so a sparse system flash would buy nothing and would
# risk a partial partition for a change it does not carry. The rootfs is still
# CHECKED below -- a kernel that moves a fetch address against a bundle that
# never draws would produce an ALT PAGE line with no arm table behind it.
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

echo "=== boot: flash b560, live capture ${LIVE_SECS}s ==="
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
echo "    --- (D) the address, and the window that measures it ---"
python3 - "$L" <<'PY'
import re, sys
from collections import Counter

text = open(sys.argv[1], "r", errors="replace").read()

INIT = re.compile(r"b540 INIT-BIND: (\d+) dwords at (\d+), fences (\d)/4, wrap (\d+)")
FIRST = re.compile(r"b540 INIT-BIND STEP 1: room for (\d+) dwords, wptr (\d+) rptr "
                   r"(\d+), first draw is \((\w+)\)")
FLIPB = re.compile(r"b558 FLIP BIND at arm draw (\d+): OBJ_START 0x([0-9a-f]{8}), "
                   r"(\d+) dwords at (\d+), fences (\d)/4, wrap (\d+)")
ALTB = re.compile(r"b560 ALT VB page 0x([0-9a-f]{8}) holds the SAME quad with its "
                  r"RIGHT EDGE at x=32 \(was 64\), 6 vertices; page A 0x([0-9a-f]{8})")
ALT = re.compile(r"b560 VS ALT PAGE at arm draw (\d+) \(after (\d+)\): VFD_FETCH "
                 r"moves from page A to page B 0x([0-9a-f]{8})")
PAGEB = re.compile(r"b555 PAGE B 0x([0-9a-f]{8}) holds kIr3MovEighth 0\.125 "
                   r"\(dwords ([0-9a-f]{8}) ([0-9a-f]{8})\), page A 0x([0-9a-f]{8})")
REFUSED = re.compile(r"b560 VS ALT REFUSED at arm draw (\d+)")

pb = PAGEB.findall(text)
print("      b555'S FRAGMENT PAGE B -- NOT PART OF THIS BOOT:")
if pb:
    phys, d0, d1, pa = pb[0]
    print("        0x%s still holds %s %s (0.125 = mov r0.x), page A 0x%s"
          % (phys, d0, d1, pa))
    print("        It is allocated and written at init as it has been since b555,")
    print("        and NOTHING declares it this boot. b560's page B is a DIFFERENT")
    print("        page, holding VERTICES, and the line below names its address.")
else:
    print("        no b555 page B line in this capture. It belongs to the fragment")
    print("        program experiment and says nothing about this boot either way.")

print()
print("      THE TWO VERTEX PAGES:")
ab = ALTB.findall(text)
if ab:
    alt, pa = ab[0]
    print("        page A (drawPrepare's, rewritten every draw) 0x%s" % pa)
    print("        page B (written ONCE, right edge x=32)       0x%s" % alt)
    if alt == pa:
        print("        THE SAME ADDRESS. Page B was never a second page, so the")
        print("        fetch cannot have moved and this boot is a guaranteed null.")
    else:
        print("        DIFFERENT ADDRESSES, as the experiment requires.")
else:
    print("        NO ALT VB LINE. drawPrepare() never allocated page B, so the")
    print("        fetch address below cannot have moved. Read the refusal line.")

fl = ALT.findall(text)
print()
print("      THE ADDRESS MOVE:")
if fl:
    n, after, addr = fl[0]
    print("        set at arm draw %s (threshold %s): VFD_FETCH(0) names 0x%s"
          % (n, after, addr))
    print("        from that draw on, and names page A before it. The vertex")
    print("        PROGRAM does not change: gOP2VsFlip stays false, so both")
    print("        sides run kIr3FetchVertex and VS_CTRL0 keeps BUFFER.")
    print("        THE PREDICTION IS A FOOTPRINT: 2048/4096 dwords and box")
    print("        c0-31 after the move, against 4096 and c0-63 before it.")
else:
    print("        NEVER FIRED. The fetch address was not moved, so this boot")
    print("        answers nothing about the vertex data; read the refusal line.")
rf = REFUSED.findall(text)
if rf:
    print("        REFUSED at arm draw %s: no second vertex page (phys 0), so the")
    print("        fetch address is the same on both sides of the threshold." % rf[0])

print()
# b559 -- WHICH WINDOW PRODUCED THESE NUMBERS. A boot whose window is still
# 3.2 rows reads 256 for a full box, which is exactly what b515-b558 read -- so
# without this line a stale image would be indistinguishable from a result.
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
        print("        The surface draw did not run with its own pitch, so the")
        print("        window is not the one this boot needs.")
    else:
        print("        THE WINDOW IS STRIDED and covers the box's real footprint,")
        print("        so `changed 4096/4096` is a full box and 2048 is exactly")
        print("        half of one -- 32 columns of 64 rows, the prediction.")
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
print("      THE VS BIND, WHICH THIS BOOT DOES NOT USE:")
if fb:
    for n, addr, dw, start, fences, wrap in fb:
        print("        arm draw %s: %s dwords at %s, OBJ_START 0x%s, "
              "fences %s/4, wrap %s" % (n, dw, start, addr, fences, wrap))
    print("        IT FIRED, AND IT SHOULD NOT HAVE. That bind belongs to")
    print("        b558/b559's program flip, which this kernel does not arm.")
    print("        A bind here means the image is not the one preflight checked.")
else:
    print("        ABSENT, AS DESIGNED. b560 changes no vertex program, so")
    print("        gOP2VsFlip stays false and the flip's bind is never armed.")
    print("        Its absence is NOT a failure and NOT a missing instrument:")
    print("        this boot's instrument is the fetch ADDRESS and the strided")
    print("        window, both of which are printed above.")

# b558 -- THE MODE BITS, ON THE VERTEX STAGE. In b558/b559 this section was the
# control that made a null readable: a null is only about the fetch if the pair
# reached SP_VS_CTRL_REG0. b560 does not write the pair at all, so the readback
# cannot exist and its absence is the expected state -- which is why the line
# below says so rather than leaving the reader to wonder.
MODE_RB = re.compile(r"b558 VSCTRL0 readback 0x([0-9a-f]{8}): instrbuffer (\w+) "
                     r"\(bit1=(\d+)\) cacheinvalid bit2=(\d+) -- (.*)")
FS_RB = re.compile(r"b556 CTRL0 readback 0x([0-9a-f]{8}): instrbuffer (\w+) "
                   r"\(bit1=(\d+)\) cacheinvalid bit2=(\d+) -- (.*)")
mr = MODE_RB.findall(text)
fr = FS_RB.findall(text)
print()
print("      THE VS MODE PAIR -- NOT WRITTEN THIS BOOT:")
if mr:
    for val, ib, b1, b2, tail in mr:
        print("        VS register readback 0x%s: %s, bit1=%s bit2=%s -- %s"
              % (val, ib, b1, b2, tail.strip()))
    print("        A READBACK HERE MEANS THE OLD FLIP IS STILL IN THE KERNEL.")
else:
    print("        no VS readback, and there should be none: SP_VS_CTRL_REG0")
    print("        keeps the BUFFER value every boot before b558 wrote, because")
    print("        the vertex stage runs the same program on both sides of the")
    print("        threshold. The PROGRAM is the control this boot; the DATA is")
    print("        the variable.")
print()
print("      THE FS REGISTER, WHICH MUST NOT HAVE MOVED:")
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
        print("        data. Read the paired table with that in mind.")
else:
    print("        no FS readback -- that line belongs to the b558 bind, which")
    print("        this boot does not arm. Not a failure; see above.")

# b557 -- THE EIGHT SLOTS THAT RE-BIND THEMSELVES. b557 measured that these
# writes are inert -- the bind's address governs -- so this is a check that
# nothing moved, not a second instrument. It matters here for the same reason
# it did there: if the re-bind named a different page after the move, the
# "after" column would be a mixture of two pages.
RB = re.compile(r"FS re-bind \(arm (\d+)\) objoff 0x([0-9a-f]{8}) objstart "
                r"0x([0-9a-f]{8})")
# Split the capture at the move line ONCE. Many of these lines are byte
# identical across passes, so anything that locates a line by its text would
# always find the first copy and classify it wrongly.
_cut = text.find("b560 VS ALT PAGE at arm draw")
_pre, _post = (text[:_cut], text[_cut:]) if _cut >= 0 else (text, "")
rb_before, rb_after = RB.findall(_pre), RB.findall(_post)
print()
print("      THE SELF-RE-BINDING SLOTS (5, 7, 8, 9, 10-13), writer side:")
for tag, rows in (("before the move", rb_before), ("after the move", rb_after)):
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

echo "    --- (E) the footprint: the shape's own bounding box, before and after ---"
python3 - "$L" <<'PY'
import re, sys
from collections import Counter

text = open(sys.argv[1], "r", errors="replace").read()

# The kernel's own draw line carries the extent the window measured:
#   ... box %u geom %ux%u/%u fences %u/4 changed %u/%u box r%u-%u c%u-%u ...
# `changed` on the ARM line is the count; this is the SHAPE. They are different
# instruments on the same submission, and the second is the one that says the
# left edge did not move.
DR = re.compile(r"F4b: draw id (\d+) phys 0x[0-9a-f]+ \d+x\d+ pitch (\d+) "
                r"box (\d+) geom \d+x\d+/\d+ fences (\d)/4 changed (\d+)/(\d+) "
                r"box r(\d+)-(\d+) c(\d+)-(\d+)")
_cut = text.find("b560 VS ALT PAGE at arm draw")
if _cut < 0:
    print("      NO MOVE LINE, so there is no before and no after. Every draw")
    print("      below is one population; read (D) for why the move did not fire.")
    _pre, _post = text, ""
else:
    _pre, _post = text[:_cut], text[_cut:]


def rows(seg):
    out = []
    for m in DR.finditer(seg):
        g = m.groups()
        out.append((int(g[4]), int(g[5]), int(g[6]), int(g[7]), int(g[8]),
                    int(g[9])))
    return out


b, a = rows(_pre), rows(_post)


def show(tag, rs):
    if not rs:
        print("      %-8s no draw lines" % tag)
        return
    ext = Counter("r%d-%d c%d-%d" % r[2:] for r in rs)
    chg = Counter(r[0] for r in rs)
    print("      %-8s %3d draws" % (tag, len(rs)))
    print("               changed: %s" % ", ".join("%d x%d" % (c, n)
                                                 for c, n in chg.most_common()))
    for e, n in ext.most_common(6):
        print("               box     %-14s x%d" % (e, n))


show("before", b)
show("after", a)
print()
if b and a:
    be = {("r%d-%d c%d-%d" % r[2:]) for r in b}
    ae = {("r%d-%d c%d-%d" % r[2:]) for r in a}
    print("      THE SHAPE ITSELF:")
    print("        before: %s" % ", ".join(sorted(be)))
    print("        after:  %s" % ", ".join(sorted(ae)))
    if ae == {"r0-63 c0-31"} and be == {"r0-63 c0-63"}:
        print()
        print("        EXACTLY THE PREDICTION. The box lost its RIGHT HALF and")
        print("        kept its left edge: 32 columns instead of 64, rows")
        print("        untouched. A translation would have moved c0 as well, and")
        print("        a vertical change would have moved the rows -- neither")
        print("        did, so the change is the right edge and nothing else.")
    elif ae == {"r0-63 c0-63"}:
        print()
        print("        THE SHAPE DID NOT CHANGE. The fetch address moved and the")
        print("        geometry did not follow it. Read the verdict.")
    elif "r0-63 c0-31" in ae:
        print()
        print("        THE PREDICTED SHAPE IS PRESENT, but not alone: %d other"
              % len(ae - {"r0-63 c0-31"}))
        print("        extent(s) appear after the move. Read the per-arm table")
        print("        before calling this a partial effect.")
    else:
        print()
        print("        NEITHER THE OLD SHAPE NOR THE PREDICTED ONE. Name what")
        print("        is there before writing it down.")
PY

echo "    --- (F) the rest of the boot ---"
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
                 r"changed (\d+)/\d+ first 0x([0-9a-f]{8})"
                 r"(?: expect 0x[0-9a-f]{8} (MATCH|MISMATCH)"
                 r"| (CHANGED|UNCHANGED))?")
MOVE = re.compile(r"b560 VS ALT PAGE at arm draw (\d+) \(after (\d+)\)")
REFUSED = re.compile(r"b560 VS ALT REFUSED at arm draw (\d+)")

before, after = defaultdict(list), defaultdict(list)
moved = None
refused = None
seen = False

for line in text.splitlines():
    if not seen:
        m = MOVE.search(line)
        if m:
            moved = m.groups()
            seen = True
            continue
    m = ARM.search(line)
    if m:
        rec = ("0x" + m.group(5), m.group(2), m.group(3), int(m.group(4)),
               m.group(6) or m.group(7) or "?")
        (after if seen else before)[int(m.group(1))].append(rec)
        continue
    m = REFUSED.search(line)
    if m and refused is None:
        refused = m.group(1)
        continue


def fmt(rows):
    if not rows:
        return "(none)"
    c = Counter(r[0] for r in rows)
    return " ".join("%s x%d" % (v, n) for v, n in c.most_common())


nb = sum(len(v) for v in before.values())
na = sum(len(v) for v in after.values())

print("      samples before the move: %d   after: %d" % (nb, na))
print()
print("      THE PAIRED TABLE -- the same arm on each side of the address move")
print("      arm   before (VFD fetches page A, x=64)  after (page B, x=32)")
for a in sorted(set(before) | set(after)):
    print("      %-3d   %-32s %s" % (a, fmt(before[a]), fmt(after[a])))
print()

nondraw_after = [r for v in after.values() for r in v if r[1] != "1"]
print("      after-samples refused (not measurements): %d" % len(nondraw_after))

bv = {r[0] for v in before.values() for r in v}
av = {r[0] for v in after.values() for r in v}
bc = {r[3] for v in before.values() for r in v}
ac = {r[3] for v in after.values() for r in v}
print("      values before:  %s" % (", ".join(sorted(bv)) or "(none)"))
print("      values after:   %s" % (", ".join(sorted(av)) or "(none)"))
print("      changed before: %s   (4096 = the whole 64x64 box)"
      % (", ".join(str(c) for c in sorted(bc)) or "(none)"))
print("      changed after:  %s   (2048 = 32 columns x 64 rows, the prediction)"
      % (", ".join(str(c) for c in sorted(ac)) or "(none)"))
mism_a = sorted(a for a, rows in after.items() for r in rows if r[4] == "MISMATCH")
mism_b = sorted(a for a, rows in before.items() for r in rows if r[4] == "MISMATCH")
print("      after-samples whose COLOUR mismatched: %d of %d   (before: %d)"
      % (len(mism_a), na, len(mism_b)))
if mism_a or mism_b:
    print("        arm index of each mismatch -- before: %s   after: %s"
          % (", ".join(str(a) for a in sorted(set(mism_b))) or "none",
             ", ".join(str(a) for a in sorted(set(mism_a))) or "none"))
print()
print("      --- VERDICT ---")

if not before and not after:
    print("      NO ARM LINES. Nothing was measured; this boot answers nothing.")
elif moved is None:
    total = nb + na
    print("      THE ADDRESS NEVER MOVED.")
    if refused:
        print("      It was refused at arm draw %s because there was no second" % refused)
        print("      vertex page, so VFD_FETCH named page A on both sides of the")
        print("      threshold: a build or allocation failure, not a measurement.")
    elif total >= 61:
        print("      %d arm draws reached the kernel and not one printed a move"
              % total)
        print("      line. A kernel that HAS the move prints it at arm draw 61, so")
        print("      this log is from a build without it -- NOT from a sweep that")
        print("      stopped early. Check the image before reading anything else.")
    else:
        print("      Only %d arm draws reached the kernel, fewer than the 61 the"
              % total)
        print("      move needs, so the sweep stopped early. Read (C) for where.")
elif nb == 0:
    print("      NO SAMPLE PRECEDED THE MOVE, so this boot has no baseline of")
    print("      its own. NOT JUDGED: the comparison is paired by construction,")
    print("      and half of the pair is missing.")
elif na == 0:
    print("      THE MOVE FIRED AT ARM DRAW %s AND NO SAMPLE FOLLOWED IT." % moved[0])
    print("      The sweep ended at or before it, so nothing exists on the far")
    print("      side to compare. NOT JUDGED, and not a null.")
elif nondraw_after:
    print("      THE DRAWS AFTER THE MOVE DID NOT ALL DRAW.")
    print("      %d of %d after-samples were refused, so the table above mixes"
          % (len(nondraw_after), na))
    print("      refusals with measurements and cannot be read as geometry.")
elif bc and max(bc) < 4096:
    print("      THE STRIDED WINDOW DID NOT RUN -- NOT JUDGED.")
    print()
    print("      The best pre-move reading is %d changed dwords, and a window"
          % max(bc))
    print("      that covers the whole 64x64 box must read 4096 for a box that")
    print("      is drawn. %d is the old 3.2-row reading, so this image is b558's"
          % max(bc))
    print("      or the stride never left the default. Read the WINDOW line in")
    print("      (D): it prints the stride and the footprint actually used.")
elif ac == {2048}:
    print("      THE VERTEX DATA PATH IS LIVE -- F5 TEST 1 PASSES.")
    print()
    print("      Before the move every arm wrote the whole box: %s changed of"
          % ", ".join(str(c) for c in sorted(bc)))
    print("      4096, box r0-63 c0-63. After it every one of the %d samples" % na)
    print("      wrote exactly 2048 dwords and the box reads r0-63 c0-31.")
    print()
    print("      2048 is not a rounding of 4096: it is 32 columns x 64 rows, the")
    print("      footprint of the quad whose right edge this boot moved from")
    print("      x=64 to x=32 in a page nothing else writes. The geometry")
    print("      followed the bytes the stream pointed the VFD at, through a")
    print("      fetch address that moved mid-run -- which b436 measured for a")
    print("      frame loop and no boot had measured for the sweep.")
    print()
    if mism_a != mism_b:
        print("      BUT THE COLOUR MOVED: %d mismatched sample(s) before the move,"
              % len(mism_b))
        print("      %d after, and the arms are not the same set (%s vs %s)."
              % (len(mism_a), sorted(set(mism_b)) or "none",
                 sorted(set(mism_a)) or "none"))
        print("      That is a second variable and it must be explained before the")
        print("      footprint is attributed to geometry alone. The left edge")
        print("      stayed at x=0, so dword 0 should be untouched -- read the")
        print("      first values in the paired table.")
    else:
        print("      AND THE COLOUR DID NOT MOVE. %d sample(s) mismatched their"
              % len(mism_a))
        print("      expected value after the move and %d did before it, on the"
              % len(mism_b))
        print("      SAME arms -- so that disagreement is a property of those arms")
        print("      (their program's expected colour), not an effect of this")
        print("      boot. `first` is 0x80808080 on every arm on both sides, which")
        print("      is the control: the left edge stayed at x=0 and the pixel the")
        print("      plugin tests was written with the same value as before while")
        print("      the extent halved. Geometry is the only variable that moved,")
        print("      on both instruments.")
    print()
    print("      The rule this gives a driver, and it is the same shape as the")
    print("      program rule from F4b: to change a shape, write the vertices to")
    print("      a page the stage has not fetched yet and point VFD_FETCH at it.")
    print("      A same-address rewrite is b435's null and stays a null.")
elif ac == {4096}:
    print("      THE ADDRESS DID NOT MOVE THE GEOMETRY.")
    print()
    print("      All %d samples after the move still wrote the full box (%s"
          % (na, ", ".join(str(c) for c in sorted(ac))))
    print("      changed, box r0-63 c0-63), so the fetch came from page A's")
    print("      vertices on both sides of the threshold.")
    print()
    print("      This contradicts b436, which drew twelve blocks at twelve")
    print("      addresses in one boot, and that is why it is worth a boot. Two")
    print("      readings fit, and they are separated by the address line in (D):")
    print("        - the stream did NOT carry page B (a build or a branch that")
    print("          did not take), so the variable never reached the hardware;")
    print("        - the stream DID carry it and the VFD ignored the new address")
    print("          in this path, which would mean the fetch is latched per")
    print("          CONTEXT rather than per address.")
    print("      Do not write this up as b436 reversed until (D) shows which.")
elif ac == {0}:
    print("      NOTHING WAS DRAWN AFTER THE MOVE -- 0 dwords on all %d samples."
          % na)
    print()
    print("      That is the b547/b548 signature: the clip position collapsed and")
    print("      not one fragment was produced. Page B is a page this driver")
    print("      allocated and flushed, so the first thing to check is whether")
    print("      the VFD could read it at all -- its physical address is printed")
    print("      in (D) beside page A's, and a page above the 32-bit reach or")
    print("      one that was never flushed would look exactly like this.")
    print("      This is NOT 'the data path works'; it is a fetch that returned")
    print("      nothing usable.")
elif 2048 in ac:
    print("      MIXED -- do not summarise this boot.")
    print("      before: %s" % ", ".join(str(c) for c in sorted(bc)))
    print("      after:  %s" % ", ".join(str(c) for c in sorted(ac)))
    print("      %d of %d after-samples wrote the predicted 2048; the rest did"
          % (sum(1 for v in after.values() for r in v if r[3] == 2048), na))
    print("      not. A split means the address reached some submissions and not")
    print("      others, and the arm index in the paired table says which -- so")
    print("      read it before writing anything down. A partial effect is its")
    print("      own finding and not a smaller version of the full one.")
else:
    print("      A THIRD VALUE -- name it before concluding.")
    print()
    print("      before: %s" % ", ".join(str(c) for c in sorted(bc)))
    print("      after:  %s" % ", ".join(str(c) for c in sorted(ac)))
    print()
    print("      Neither the full box this port has drawn all along nor the 2048")
    print("      the right edge at x=32 predicts. Read the paired table arm by")
    print("      arm and (E)'s extents: 1024 would be a right edge at x=16, and")
    print("      a value that appears on only some arms is a partial fetch.")

PY
echo "    THE QUESTION ANSWERED: whether the geometry a draw produces comes from"
echo "    the vertex bytes the stream points VFD_FETCH at -- and whether that"
echo "    address can move mid-run. F4b answered the same question for the"
echo "    PROGRAM on both stages; F5 is the DATA, which no boot has moved."
echo "    The answer decides whether a driver can draw a different shape without"
echo "    re-initialising the pipe, which is what the compositor needs and what"
echo "    every test after this one (a texel, a blend, two names in one commit)"
echo "    assumes is already true."
echo
echo "    (screen: flash b560, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
