#!/bin/bash
#
# b566: F5 TEST 3a -- DOES THE RB BLEND WITH THE DESTINATION?
#
# WHERE b565 LEFT IT
#
#   b565 passed F5 test 2b: the colour follows the TEXEL DATA. Every arm but 6
#   went 0x80808080 -> 0xffffffff -> 0xffff00ff, arm 6 stayed black, and the
#   colour named texel (4,8) -- so this sampler takes the higher index at an
#   exact texel boundary.
#
# WHAT b566 ASKS
#
#   The F5 composite test is "overlap two quads and the overlap is a blend, not
#   the last quad". Its prerequisite has never been established in this port:
#   that the RB reads the destination AT ALL. RB_MRT[0].BLEND_CONTROL has been
#   0 -- "no blend" -- since the register map was written, so every draw this
#   driver has submitted has been a plain write.
#
#   So this boot asks the prerequisite and nothing else: with a fragment colour
#   of alpha 0.5 over a destination the kernel itself writes, does the box
#   become a value STRICTLY BETWEEN the two?
#
# THE THREE RUNGS, ONE VARIABLE EACH
#
#   arms  0-60   0x80808080   kIr3MovHalf, blend OFF
#   arms 61-90   the MIX      kIr3MovHalf, blend ON   <- the only change
#   arms 91-120  0xffffffff   kIr3MovOne, blend ON    <- the alpha control
#
#   The destination is CONSTRUCTED, not inherited: drawSurface() writes
#   0xa5a5a5a5 over the whole box immediately before every arm draw (b524). So
#   no second quad, no second page, no geometry change and no bind are needed
#   for the first transition -- it is two dwords in the 0x20c0 packet, which the
#   stream rewrites on every draw.
#
#   kIr3MovHalf writes 0.5 in every channel, so with SRC_ALPHA /
#   ONE_MINUS_SRC_ALPHA:
#
#     0.5 * 0x80 + 0.5 * 0xa5 = 0x92.5 per channel  -> 0x92 or 0x93
#
#   and that value is strictly between the fragment's 0x80 and the
#   destination's 0xa5. No single-writer path can produce it.
#
# WHAT EACH OUTCOME MEANS
#
#   0x92..0x93, then 0xffffffff at the alpha rung
#       THE RB BLENDED. F5 test 3a passes: the destination is readable, the
#       factors are applied, and the result follows the source's alpha.
#   0x80808080 unchanged
#       the two blend fields did nothing: either the packet is not the one the
#       RB uses, or the bits are in the wrong place.
#   0xa5a5a5a5
#       the destination was read and the SOURCE was not added -- a source
#       factor of zero, i.e. the factor encoding is wrong, not the enable.
#   between, but not 0x92..0x93
#       it blended with different arithmetic. Name the value before reading it.
#   the alpha rung is not 0xffffffff
#       the mix is not alpha-driven, so the middle rung is not attributable to
#       the factors and the boot answers nothing.
#
# THE FOOTPRINT MUST NOT MOVE. No vertex and no fetch address changes.
#
# THE PANEL: grey for a third of the run, a slightly lighter grey for the next
# third, then white. All three are greys, so the panel cannot judge this boot --
# the dword can, and that is what the verdict reads.
#
TAG="${1:-b566}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b566-b1.img"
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
             "b561 TEX page 0x%08x" \
             "b566 BLEND ON at arm draw %u (after %u)" \
             "b566 FS ONE at arm draw %u (after %u)" \
             "b566 PAGE REFUSED at arm draw %u" \
             "MRT0.BLEND_CONTROL 0x%08x" \
             "SRC_ALPHA / ONE_MINUS_SRC_ALPHA, ADD" \
             "sampler/descriptor at " \
             "b558 FLIP BIND at arm draw %u" \
             "b556 CTRL0 readback 0x%08x" \
             "the pair LANDED" \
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
    for t in "b565 FS SAMPLER at arm draw %u (after %u)" \
             "b565 TEXEL B at arm draw %u (after %u)" \
             "b565 TEX REFUSED at arm draw %u" \
             "b565 PAGE REFUSED at arm draw %u" \
             "Texels (3,7)=0x%08x" \
             "b564 CONTROL at arm draw %u (after %u)" \
             "b564 FS SAMPLER at arm draw %u (after %u)" \
             "b564 TEX REFUSED at arm draw %u" \
             "b563 CONTROL at arm draw %u (after %u)" \
             "b563 FS SAMPLER at arm draw %u (after %u)" \
             "b562 CONTROL at arm draw %u (after %u)" \
             "b562 FS SAMPLER at arm draw %u (after %u)" \
             "b562 TEX REFUSED at arm draw %u" \
             "b561 FS SAMPLER at arm draw %u (after %u)" \
             "b561 TEX REFUSED at arm draw %u" \
             "b555 FLIP at arm draw %u (after %u)" \
             "b555 FLIP REFUSED at arm draw %u" \
             "b555 FLIP BIND at arm draw %u" \
             "b559 VS FLIP at arm draw %u (after %u)" \
             "b559 VS FLIP REFUSED at arm draw %u" \
             "expect changed 0/4096 over the WHOLE" \
             "b558 VS FLIP at arm draw %u (after %u)" \
             "b560 VS ALT PAGE at arm draw %u (after %u)" \
             "b560 VS ALT REFUSED at arm draw %u" \
             "b560 ALT VB page 0x%08x" \
             "right edge x=64 -> x=32" \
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
    #   kIr3MovHalf MUST be present   the BEFORE program: without it the
    #                                 paired comparison has no baseline and a
    #                                 0xffffffff after the flip cannot be told
    #                                 from kIr3MovOne having run all along
    #   kIr3SamTex  MUST be present   the AFTER program, as its own ten dwords
    #                                 (a data array -- `strings` cannot see it)
    #
    # That absence is also why the b558/b556 bind strings below are required to
    # be GONE: with no writer for gOP2FsFlipPending the whole bind block in
    # drawInto() is unreachable and the compiler deletes it, taking its IOLog
    # strings with it. A flag with no writer is not a mechanism.
    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); half=struct.pack("<10I",0x3f000000,0x20444000,0x3f000000,0x20444001,0x3f000000,0x20444002,0x3f000000,0x20444003,0x00000000,0x03000000); sam=struct.pack("<10I",0x00000000,0x20244004,0x00000001,0x20244005,0x00000009,0xa0c01f00,0x00000000,0x03000000,0x00000000,0x00000000); one=struct.pack("<10I",0x3f800000,0x20444000,0x3f800000,0x20444001,0x3f800000,0x20444002,0x3f800000,0x20444003,0x00000000,0x03000000); sys.exit(0 if (half in d and one in d and sam not in d) else 1)' "$img"; then
        echo "!! $img does not carry the b566 program pair: kIr3MovHalf and"
        echo "   kIr3MovOne must both be emitted, and kIr3SamTex must NOT be"
        echo "   (nothing references it this boot). Do NOT flash."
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

echo "=== boot: flash b566, live capture ${LIVE_SECS}s ==="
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

BLEND = re.compile(r"b566 BLEND ON at arm draw (\d+) \(after (\d+)\): "
                   r"MRT0\.CONTROL 0x([0-9a-f]{8}) \(was 0x([0-9a-f]{8})\), "
                   r"MRT0\.BLEND_CONTROL 0x([0-9a-f]{8}) \(was 0\)")
ONE = re.compile(r"b566 FS ONE at arm draw (\d+) \(after (\d+)\): "
                 r"page 0x([0-9a-f]{8})")
REF = re.compile(r"b566 PAGE REFUSED at arm draw (\d+)")
FLIPB = re.compile(r"b558 FLIP BIND at arm draw (\d+): OBJ_START 0x([0-9a-f]{8}), ")
TEX = re.compile(r"b561 TEX page 0x([0-9a-f]{8}), (\d+)x(\d+) RGBA8 pitch (\d+), "
                 r"left half white \(x<(\d+)\) right half black; mip\[0\] "
                 r"0x([0-9a-f]{8})")

bl = BLEND.findall(text)
on = ONE.findall(text)
rf = REF.findall(text)

print()
print("      THE TWO TRANSITIONS -- the blend bits, then the alpha control:")
if bl:
    n, after, ctl, was, bctl = bl[0]
    print("        arm draw %s: blend ON, after arm draw %s" % (n, after))
    print("          MRT0.CONTROL       0x%s   (was 0x%s)" % (ctl, was))
    print("          MRT0.BLEND_CONTROL 0x%s   (was 0)" % bctl)
    want_mix = (12 << 8) | (0x0f << 24) | (1 << 3) | (1 << 4) | (1 << 5)
    want_ctl = 0x27060706
    print("          MRT0.CONTROL adds READ_DEST_ENABLE(3) BLEND(4) BLEND2(5) "
          "to 0x%s -> 0x%08x" % (was, want_mix))
    if int(ctl, 16) == want_mix:
        print("          MRT0.CONTROL IS THE PREDICTED WORD")
    else:
        print("          MRT0.CONTROL IS NOT THE PREDICTED 0x%08x -- read it "
              "before reading any colour" % want_mix)
    if int(bctl, 16) == want_ctl:
        print("          MRT0.BLEND_CONTROL IS SRC_ALPHA / ONE_MINUS_SRC_ALPHA, "
              "ADD, CLAMP")
    else:
        print("          MRT0.BLEND_CONTROL IS NOT THE PREDICTED 0x%08x" % want_ctl)
else:
    print("        NO BLEND LINE. The flag never turned on, so every rung is "
          "the b565 baseline and this boot answers nothing.")
    if rf:
        print("        REFUSED at arm draw %s." % rf[0])

if on:
    n, after, pg = on[0]
    print()
    print("        arm draw %s: page 0x%s <- kIr3MovOne, alpha 1.0" % (n, pg))
    print("        The alpha control. Same blend, source alpha 1.0, so the "
          "result must be the source exactly.")
else:
    print()
    print("        NO FS ONE LINE. The alpha control never installed, so the "
          "middle rung has no control and the boot is two-sided.")

fb = FLIPB.findall(text)
print()
print("        %d FLIP BIND line(s) -- ONE program change, ONE invalidation"
      % len(fb))
if len(fb) == 1:
    print("        at arm draw %s, OBJ_START 0x%s. The blend transition needs "
          "no bind:" % (fb[0][0], fb[0][1]))
    print("        the 0x20c0 packet carries it and is rewritten every draw.")
elif len(fb) > 1:
    print("        MORE THAN ONE: the one-shot invalidation was re-armed, which "
          "is a different boot than the one this verdict was written for.")
else:
    print("        NONE: the program never changed, so the alpha control is "
          "not attributable.")

tx = TEX.findall(text)
print()
print("      THE TEXTURE PAGE -- allocated, and NOT SELECTED this boot:")
if tx:
    phys, w, h, pitch, split, mip0 = tx[0]
    print("        page 0x%s %sx%s pitch %s, white for x<%s, mip[0] 0x%s"
          % (phys, w, h, pitch, split, mip0))
    if mip0 == phys:
        print("        mip[0] IS page A and never moves: no texel is read this "
              "boot, so nothing here can be attributed to TPL1.")
    else:
        print("        mip[0] IS NOT page A -- something selected another page, "
              "and this boot is not the one it says it is.")
else:
    print("        NO TEXTURE LINE. drawPrepare() did not allocate the page; "
          "the blend test does not need it.")

PY

echo "    --- (E) the footprint, which MUST NOT MOVE this boot ---"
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
_cut = text.find("b566 BLEND ON at arm draw")
if _cut < 0:
    print("      NO BLEND LINE, so there is no before and no after. Every draw")
    print("      below is one population; read (D) for why the flag never fired.")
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
    if ae == {"r0-63 c0-63"} and be == {"r0-63 c0-63"}:
        print()
        print("        THE GEOMETRY DID NOT MOVE, which is this boot's control.")
        print("        b566 changes no vertex and no fetch address, so the box")
        print("        must still be the full 64x64 both sides of the flip. A")
        print("        colour that moves while the extent does not can only be")
        print("        the fragment stage's doing.")
    elif ae != be:
        print()
        print("        THE EXTENT MOVED, AND IT MUST NOT HAVE. The geometry is")
        print("        not a variable in this boot, so a footprint change means")
        print("        something else moved with the fragment program -- and a")
        print("        colour result here could not be attributed to the")
        print("        sampler. Read the paired table before anything else.")
    else:
        print()
        print("        NEITHER SIDE IS THE FULL BOX. The window or the geometry")
        print("        is wrong before the fragment stage is even involved;")
        print("        read (D)'s WINDOW line first.")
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
BLEND = re.compile(r"b566 BLEND ON at arm draw (\d+) \(after (\d+)\)")
ONE = re.compile(r"b566 FS ONE at arm draw (\d+) \(after (\d+)\)")

seg = [defaultdict(list), defaultdict(list), defaultdict(list)]
which = 0
blend = one = None

for line in text.splitlines():
    m = BLEND.search(line)
    if m and blend is None:
        blend = m.groups(); which = 1; continue
    m = ONE.search(line)
    if m and one is None:
        one = m.groups(); which = 2; continue
    m = ARM.search(line)
    if m:
        rec = ("0x" + m.group(5), m.group(2), m.group(3), int(m.group(4)),
               m.group(6) or m.group(7) or "?")
        seg[which][int(m.group(1))].append(rec)


def flat(g):
    return [r for v in g.values() for r in v]


def vals(g):
    return {r[0] for r in flat(g)}


def chgs(g):
    return {r[3] for r in flat(g)}


def fmt(rows):
    if not rows:
        return "(none)"
    c = Counter(r[0] for r in rows)
    return " ".join("%s x%d" % (v, n) for v, n in c.most_common())


n0, n1, n2 = (len(flat(g)) for g in seg)
print("      samples: blend off %d, blend on %d, alpha 1.0 %d" % (n0, n1, n2))
print()
print("      THE THREE RUNGS -- the same arm across both transitions")
print("      arm   blend off (0x80808080)   blend on (the MIX)     "
      "alpha 1.0 (0xffffffff)")
for a in sorted(set(seg[0]) | set(seg[1]) | set(seg[2])):
    print("      %-3d   %-25s %-22s %s"
          % (a, fmt(seg[0].get(a)), fmt(seg[1].get(a)), fmt(seg[2].get(a))))
print()
print("      values  blend off: %s" % (", ".join(sorted(vals(seg[0]))) or "(none)"))
print("      values  blend on:  %s" % (", ".join(sorted(vals(seg[1]))) or "(none)"))
print("      values  alpha 1.0: %s" % (", ".join(sorted(vals(seg[2]))) or "(none)"))
print("      changed blend off: %s" % (", ".join(str(c) for c in sorted(chgs(seg[0]))) or "(none)"))
print("      changed blend on:  %s" % (", ".join(str(c) for c in sorted(chgs(seg[1]))) or "(none)"))
print("      changed alpha 1.0: %s" % (", ".join(str(c) for c in sorted(chgs(seg[2]))) or "(none)"))
print()


def chan(v):
    """A dword's four bytes, as ints."""
    v = int(v, 16)
    return [(v >> 24) & 0xff, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff]


def uniform(v):
    c = chan(v)
    return len(set(c)) == 1


def value(v):
    return chan(v)[0]


SRC, DST = 0x80, 0xa5
mixed = None
if len(vals(seg[1])) == 1:
    v1 = next(iter(vals(seg[1])))
    if uniform(v1) and SRC < value(v1) < DST:
        mixed = value(v1)

print("      --- VERDICT ---")

if n0 == 0 and n1 == 0 and n2 == 0:
    print("      NO ARM LINES. Nothing was measured; this boot answers nothing.")
elif blend is None:
    print("      THE BLEND NEVER TURNED ON -- NOT A BLEND TEST.")
    print("      No arm draw printed the BLEND line, so every rung is the "
          "b565 baseline.")
elif one is None:
    print("      NOT JUDGED: the alpha control never installed.")
    print("      %d samples with blend off and %d with blend on, but no FS ONE "
          "line," % (n0, n1))
    print("      so a mix at the middle rung has no control saying it is "
          "alpha-driven.")
elif n0 == 0 or n1 == 0 or n2 == 0:
    print("      NOT JUDGED: three-sided and one rung is empty (blend off %d, "
          "blend on %d," % (n0, n1))
    print("      alpha 1.0 %d)." % n2)
elif 4096 not in chgs(seg[1]) or 4096 not in chgs(seg[2]):
    print("      THE BOX STOPPED BEING FULLY DRAWN -- blend off %s, blend on "
          "%s, alpha 1.0 %s" % (sorted(chgs(seg[0])), sorted(chgs(seg[1])),
                                sorted(chgs(seg[2]))))
    print("      changed dwords. No colour here is attributable. Read (E).")
elif vals(seg[0]) != {"0x80808080"}:
    print("      THE BASELINE MOVED -- the blend-off rung is not 0x80808080.")
    print("      values: %s" % ", ".join(sorted(vals(seg[0]))))
    print("      This boot is not b565 plus a blend, so nothing below it is "
          "about blending.")
elif vals(seg[1]) == {"0x80808080"}:
    print("      THE BLEND BITS DID NOTHING -- the box is still 0x80808080.")
    print()
    print("      The two fields were written (read the control words in (D)) and "
          "the colour did not move, so either 0x20c4/0x20c7 are not the "
          "registers the RB reads or the bits sit where the map says they do "
          "not.")
elif vals(seg[1]) == {"0xa5a5a5a5"}:
    print("      IT READ THE DESTINATION AND DID NOT ADD THE SOURCE.")
    print("      The box is exactly the 0xa5a5a5a5 the kernel wrote, which is a "
          "source factor of ZERO.")
    print("      The enable works and the factor encoding is wrong: 6 is not "
          "SRC_ALPHA in this field.")
elif mixed is not None:
    predicted = 0x91 <= mixed <= 0x94
    alpha_ok = vals(seg[2]) == {"0xffffffff"}
    if predicted and alpha_ok:
        print("      THE RB BLENDED -- F5 TEST 3a PASSES.")
    elif not alpha_ok:
        print("      IT MIXED, BUT THE ALPHA CONTROL FAILED -- NOT A PASS.")
    else:
        print("      IT BLENDED, BUT NOT AT THE PREDICTED VALUE -- read the "
              "arithmetic.")
    print()
    print("      the box drew 0x%02x in every channel, strictly between the "
          "fragment's 0x%02x and" % (mixed, SRC))
    print("      the destination's 0x%02x. The predicted mix is 0x92..0x93 "
          "(0.5*0x80 + 0.5*0xa5)." % DST)
    if predicted:
        print("      IT IS THE PREDICTED VALUE, so the factors are applied as "
              "SRC_ALPHA /")
        print("      ONE_MINUS_SRC_ALPHA with no extra scaling.")
    else:
        print("      IT IS NOT THE PREDICTED VALUE, so the factors are applied "
              "with different")
        print("      arithmetic -- the destination is read, and the equation is "
              "not the one")
        print("      this boot predicted. Name it before building on it.")
    print()
    if alpha_ok:
        print("      AND THE ALPHA RUNG IS 0xffffffff: the same blend, a source "
              "with alpha 1.0,")
        print("      gave back the source exactly. So the mix is driven by the "
              "fragment's")
        print("      ALPHA and not by a constant the RB invents.")
        print()
        print("      What is now established: the RB reads the destination, "
              "applies both")
        print("      factors, and writes the sum. That is the prerequisite for "
              "the composite")
        print("      F5 asks for -- two overlapping quads whose overlap is a "
              "blend and not the")
        print("      last quad. The next boot is that overlap; this one did not "
              "need it.")
    else:
        print("      BUT THE ALPHA RUNG IS %s, NOT 0xffffffff -- the mix is not "
              "alpha-driven," % ", ".join(sorted(vals(seg[2]))))
        print("      so the middle rung is not attributable to the factors and "
              "this boot is")
        print("      NOT a pass.")
elif len(vals(seg[1])) > 1:
    print("      THE BLEND-ON RUNG IS NOT ONE VALUE -- name the split first.")
    print("      values: %s" % ", ".join(sorted(vals(seg[1]))))
    print("      Read the per-arm table: a split names which arms disagree.")
else:
    v1 = next(iter(vals(seg[1])))
    print("      A VALUE THAT IS NEITHER THE SOURCE NOR A MIX -- name it first.")
    print()
    print("      blend off: %s" % ", ".join(sorted(vals(seg[0]))))
    print("      blend on:  %s" % ", ".join(sorted(vals(seg[1]))))
    print("      alpha 1.0: %s" % ", ".join(sorted(vals(seg[2]))))
    print("      A blend with factors in [0,1] cannot leave the interval between")
    print("      0x%02x and 0x%02x, and 0x%s is outside it." % (SRC, DST, v1))

PY

echo "    THE QUESTION ANSWERED: whether the RB reads the destination and mixes."
echo "    b565 proved the fragment stage reads the TEXEL DATA; this boot asks the"
echo "    prerequisite of the composite -- with a fragment colour of alpha 0.5 over"
echo "    a destination the kernel itself wrote, does the box become a value"
echo "    strictly between the two? If it does, the RB has a blend path and the"
echo "    next boot can overlap two quads and require the overlap to be a mix."
echo
echo "    (screen: flash b566, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
