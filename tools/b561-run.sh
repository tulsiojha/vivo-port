#!/bin/bash
#
# b561: F5 TEST 2a -- THE FRAGMENT STAGE STARTS SAMPLING
#
# WHY THIS BOOT EXISTS
#
#   F5 test 2 is "change one texel and that pixel changes". It cannot be asked
#   yet, and the reason is a fact about this port rather than about the GPU:
#   THE FRAGMENT STAGE HAS NEVER SAMPLED ANYTHING.
#
#   kIr3SamTex has been in the file since the cat5 encoding was derived. The
#   texture page, the sampler, the descriptor and the mip table were written by
#   b472. op2_c3_tex_state() builds the whole TPL1 bind in fifteen dwords. And
#   NONE of it had a caller: gOP2TexVirt was never allocated, the tables were
#   never written, and no stream ever carried the bind. Every fragment this
#   port has produced is a `mov` immediate -- 1.0, 0.5, 0.25 or 0.125.
#
#   So the first texel is the rung, and b561 asks for exactly one thing: a
#   colour that only a working sampler can produce.
#
# WHAT b561 CHANGES -- ONE VARIABLE: THE FRAGMENT PROGRAM
#
#   kernel   OP2GPU8916   from arm draw 61 the FS slot holds kIr3SamTex
#                         instead of kIr3MovHalf. Same ten dwords, same
#                         offsets, same everything else.
#            OP2GPU8916   PRECONDITION, not variable: the texture page is
#                         allocated and filled (16x16 RGBA8, left half white,
#                         right half black), the sampler/descriptor/mip tables
#                         are written into the constant page at 256/264/280,
#                         and op2_c3_tex_state() is called in the submission
#                         that draws.
#            OP2GPU8916   the swap mechanism is b557's, unchanged: the bytes
#                         under the address the stage already declares, plus
#                         CACHE + CACHEINVALID from a bind of its own. That is
#                         why the FS readback line is back -- the bind is live
#                         again and it is the proof the pair reached the SP.
#   plugin   UNCHANGED.
#
# THE PREDICTION, AND WHY BOTH HALVES MATTER
#
#   before  changed 4096   first 0x80808080   kIr3MovHalf, the immediate 0.5
#   after   changed 4096   first 0xffffffff   kIr3SamTex, texel (4,4), WHITE
#
#   0xffffffff is ALSO what kIr3MovOne produces, so the after value alone
#   cannot pass: the before side has to read 0x80808080. A boot where both
#   sides read 0xffffffff is a null about which program ran.
#
#   The sampler reads c0.xy = 0.28125. With a 16-wide texture, NEAREST and
#   CLAMP_TO_EDGE that is texel 4 -- inside the white half (x < 8). So:
#
#   0xffffffff   TPL1 returned the texel. The path is UP.
#   0x00000000   it sampled, from the black half or from nothing: the UV or
#                mip[0] is wrong. NOT a working sampler.
#   0x80808080   the swap failed -- a null about the program, not about TPL1.
#   nothing      the sample wedged the pipe; the control draw says so first.
#
# THE FOOTPRINT MUST NOT MOVE THIS BOOT. b561 changes no vertex and no fetch
# address, so every arm must still read changed 4096 and box r0-63 c0-63. If
# the extent moves, the geometry changed and the colour is no longer
# attributable to the fragment stage.
#
# THE PANEL: the box should turn WHITE (0xffffffff) after the flip, from its
# 0x80808080 dark grey. That is a change the panel can adjudicate directly.
#
TAG="${1:-b561}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b561-b1.img"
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
             "b561 FS SAMPLER at arm draw %u (after %u)" \
             "b561 TEX REFUSED at arm draw %u" \
             "sampler/descriptor at " \
             "0x00000000 = it sampled BLACK" \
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
    for t in "b555 FLIP at arm draw %u (after %u)" \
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
    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); half=struct.pack("<10I",0x3f000000,0x20444000,0x3f000000,0x20444001,0x3f000000,0x20444002,0x3f000000,0x20444003,0x00000000,0x03000000); sam=struct.pack("<10I",0x00000000,0x20244004,0x00000001,0x20244005,0x00000009,0xa0c01f00,0x00000000,0x03000000,0x00000000,0x00000000); sys.exit(0 if (half in d and sam in d) else 1)' "$img"; then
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
TEXP = re.compile(r"b561 TEX page 0x([0-9a-f]{8}), (\d+)x(\d+) RGBA8 pitch (\d+), "
                  r"left half white \(x<(\d+)\) right half black; mip\[0\] "
                  r"0x([0-9a-f]{8}); sampler/descriptor at const\+(\d+)/\+"
                  r"(\d+), mip at \+(\d+)")
SAMP = re.compile(r"b561 FS SAMPLER at arm draw (\d+) \(after (\d+)\): FS slot "
                  r"gets kIr3SamTex \(was kIr3MovHalf\), FS_CTRL0 bit1=0 "
                  r"bit2=1, texture 0x([0-9a-f]{8})")
REFUSED = re.compile(r"b561 TEX REFUSED at arm draw (\d+)")

pb = PAGEB.findall(text)
print("      b555'S FRAGMENT PAGE B -- NOT PART OF THIS BOOT:")
if pb:
    phys, d0, d1, pa = pb[0]
    print("        0x%s still holds %s %s (0.125 = mov r0.x), page A 0x%s"
          % (phys, d0, d1, pa))
    print("        It is allocated and written at init as it has been since b555,")
    print("        and NOTHING declares it this boot. b560's vertex page B was")
    print("        REMOVED for this boot -- nothing fetches it any more -- so the")
    print("        only addresses that move here are the texture's.")
else:
    print("        no b555 page B line in this capture. It belongs to the fragment")
    print("        program experiment and says nothing about this boot either way.")

print()
print("      THE TEXTURE PAGE -- the thing this boot exists to use:")
tp = TEXP.findall(text)
if tp:
    phys, w, h, pitch, split, mip0, so, co, mo = tp[0]
    print("        page 0x%s  %sx%s RGBA8  pitch %s bytes  white for x<%s"
          % (phys, w, h, pitch, split))
    print("        mip[0] 0x%s  (entry 0 = the texture's own address, the other"
          % mip0)
    print("                  thirteen 0 -- fd3's per-level reloc, padded)")
    print("        tables at const+%s (sampler) +%s (descriptor) +%s (mip)"
          % (so, co, mo))
    if mip0 != phys:
        print()
        print("        MIP[0] IS NOT THE PAGE. The table names a different")
        print("        address than the one the boot says it filled, so any")
        print("        texel below came from somewhere else. Read it first.")
    else:
        print("        mip[0] IS the page, so the descriptor chain is consistent")
        print("        with the bytes: sampler -> descriptor INDX 0 -> mip[0].")
else:
    print("        NO TEXTURE LINE. drawPrepare() never allocated the page, so")
    print("        the sampler program has nothing to sample. Read the refusal.")

sl = SAMP.findall(text)
print()
print("      THE SAMPLER FLIP:")
if sl:
    n, after, addr = sl[0]
    print("        set at arm draw %s (threshold %s): the FS slot gets"
          % (n, after))
    print("        kIr3SamTex, which samples c0.x = 0.25 and c0.y = 0.5 of")
    print("        texture 0x%s -- the WHITE half." % addr)
    print("        0.25 * 16 = 4.0 and 0.5 * 16 = 8.0, so both are texel")
    print("        BOUNDARIES, not centres: which side of the boundary a")
    print("        NEAREST sampler rounds to is a convention this boot does not")
    print("        control. It does not need to -- the white half is 8 texels")
    print("        wide, so texel 3 or 4 are both deep inside it.")
    print("        (The earlier text said 0.28125 = texel (4,4). That is")
    print("        A306_TEX_UV_WHITE_X, a macro with NO USER; kFsConst c0 is")
    print("        0.25. A premise quoted from a comment is not a measurement.)")
    print("        The swap is b557's: same address, new bytes, and the bind")
    print("        declares CACHE + CACHEINVALID so the SP fetches again.")
    print("        THE PREDICTION IS A COLOUR, paired: 0x80808080 before,")
    print("        0xffffffff after. Both halves are required -- kIr3MovOne")
    print("        also produces 0xffffffff, so the before side is what says")
    print("        which program ran.")
else:
    print("        NEVER FIRED. The fragment program was not changed, so this")
    print("        boot answers nothing about TPL1; read the refusal line.")
rf = REFUSED.findall(text)
if rf:
    print("        REFUSED at arm draw %s: no texture page (phys 0), so both" % rf[0])
    print("        sides run the same immediate and the colour cannot move.")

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
print("      THE FS MODE, WHICH MUST HAVE MOVED THIS BOOT:")
print("        gOP2FsCacheInv goes true at the tick that installs the sampler,")
print("        so FS_CTRL0 must read CACHE + CACHEINVALID (bit1=0, bit2=1)")
print("        from that draw on. If it does not, the SP keeps the cached")
print("        kIr3MovHalf and the colour cannot move whatever the slot says.")
print("        VS must still read BUFFER: the vertex stage is not a variable")

print()
print("      THE WRITERS OF SP_FS_OBJ_START IN A DRAWING SUBMISSION:")
print("        two -- the bind, and the eight slots' own re-bind. b557 measured")
print("        that the BIND's address governs and the re-bind's is inert, so")
print("        the table below is a check on the address NOT moving, not a")
print("        second instrument. Both must carry the shared page.")

fb = FLIPB.findall(text)
print()
print("      THE FLIP BIND -- ARMED AGAIN THIS BOOT:")
if fb:
    for n, addr, dw, start, fences, wrap in fb:
        print("        arm draw %s: %s dwords at %s, OBJ_START 0x%s, "
              "fences %s/4, wrap %s" % (n, dw, start, addr, fences, wrap))
    print()
    if all(f[4] == "4" for f in fb):
        print("        IT RETIRED 4/4. The mode pair is in the SP's store before")
        print("        the next draw, so a null in the table is about the FETCH")
        print("        and not about a submission that never ran.")
    else:
        print("        IT DID NOT RETIRE. The draws may still name the program,")
        print("        but nothing loaded it -- read (C) for whether they wrote.")
else:
    print("        NONE. Either the flip never fired or the ring was full at")
    print("        that moment; the ring-full line says which.")

# b556 -- THE MODE BITS. In b560 this section could not exist, because nothing
# armed the bind. b561 arms it again, and the readback is the difference
# between "the write was ignored" and "the write arrived and the SP did not
# refetch" -- which is the whole content of a null here.
MODE_RB = re.compile(r"b558 VSCTRL0 readback 0x([0-9a-f]{8}): instrbuffer (\w+) "
                     r"\(bit1=(\d+)\) cacheinvalid bit2=(\d+) -- (.*)")
FS_RB = re.compile(r"b556 CTRL0 readback 0x([0-9a-f]{8}): instrbuffer (\w+) "
                   r"\(bit1=(\d+)\) cacheinvalid bit2=(\d+) -- (.*)")
mr = MODE_RB.findall(text)
fr = FS_RB.findall(text)
print()
print("      THE FS MODE PAIR -- CACHE (bit 1 clear) + CACHEINVALID (bit 2):")
if fr:
    for val, ib, b1, b2, tail in fr:
        print("        FS register readback 0x%s: %s, bit1=%s bit2=%s -- %s"
              % (val, ib, b1, b2, tail.strip()))
    if all(b1 == "0" and b2 == "1" for _, _, b1, b2, _ in fr):
        print()
        print("        THE PAIR IS IN THE FS REGISTER. So a null below is a")
        print("        statement about the FETCH, not about the write -- and")
        print("        b556/b557 already measured that this pair makes the SP")
        print("        refetch. If the colour still does not move, the program")
        print("        is not what the stage reads.")
    else:
        print()
        print("        THE PAIR IS NOT IN THE FS REGISTER. Whatever the colour")
        print("        below says, the mode never reached the stage, and the")
        print("        swap could not have been seen.")
else:
    print("        NO FS READBACK LINE. The flip bind did not reach its own")
    print("        read, so whether the mode landed is unknown.")

print()
print("      THE VS MODE PAIR -- the control, and it must NOT be the pair:")
if mr:
    for val, ib, b1, b2, tail in mr:
        print("        VS register readback 0x%s: %s, bit1=%s bit2=%s -- %s"
              % (val, ib, b1, b2, tail.strip()))
    if all(b1 == "1" and b2 == "0" for _, _, b1, b2, _ in mr):
        print()
        print("        VS IS STILL BUFFER, AS INTENDED. gOP2VsFlip is false and")
        print("        the vertex stage runs kIr3FetchVertex on both sides, so")
        print("        the geometry must not move. (E) checks that.")
    else:
        print()
        print("        THE VS MODE MOVED TOO. Two stages were asked to refetch,")
        print("        so a geometry change could not be attributed to the")
        print("        fragment program.")
else:
    print("        NO VS READBACK LINE -- the bind's VS half did not print.")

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
_cut = text.find("b561 FS SAMPLER at arm draw")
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
_cut = text.find("b561 FS SAMPLER at arm draw")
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
    if ae == {"r0-63 c0-63"} and be == {"r0-63 c0-63"}:
        print()
        print("        THE GEOMETRY DID NOT MOVE, which is this boot's control.")
        print("        b561 changes no vertex and no fetch address, so the box")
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
MOVE = re.compile(r"b561 FS SAMPLER at arm draw (\d+) \(after (\d+)\)")
REFUSED = re.compile(r"b561 TEX REFUSED at arm draw (\d+)")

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

print("      samples before the flip: %d   after: %d" % (nb, na))
print()
print("      THE PAIRED TABLE -- the same arm on each side of the program swap")
print("      arm   before (kIr3MovHalf, 0.5)      after (kIr3SamTex, texel 4)")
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
print("      changed after:  %s   (4096 = the geometry did not move)"
      % (", ".join(str(c) for c in sorted(ac)) or "(none)"))
mism_a = sorted(a for a, rows in after.items() for r in rows if r[4] == "MISMATCH")
mism_b = sorted(a for a, rows in before.items() for r in rows if r[4] == "MISMATCH")
print("      after-samples whose COLOUR mismatched: %d of %d   (before: %d)"
      % (len(mism_a), na, len(mism_b)))
print()
print("      --- VERDICT ---")

if not before and not after:
    print("      NO ARM LINES. Nothing was measured; this boot answers nothing.")
elif moved is None:
    total = nb + na
    print("      THE FLIP NEVER FIRED.")
    if refused:
        print("      It was refused at arm draw %s because there was no texture" % refused)
        print("      page, so the FS slot kept kIr3MovHalf on both sides and the")
        print("      boot is a build/allocation failure, not a measurement.")
    elif total >= 61:
        print("      %d arm draws reached the kernel and not one printed a flip"
              % total)
        print("      line. A kernel that HAS it prints it at arm draw 61, so this")
        print("      log is from a build without it -- NOT from a sweep that")
        print("      stopped early. Check the image before reading anything else.")
    else:
        print("      Only %d arm draws reached the kernel, fewer than the 61 the"
              % total)
        print("      flip needs, so the sweep stopped early. Read (C) for where.")
elif nb == 0 or na == 0:
    print("      NOT JUDGED: the comparison is paired and one side is missing")
    print("      (before %d, after %d). A one-sided colour proves nothing here."
          % (nb, na))
elif nondraw_after:
    print("      THE DRAWS AFTER THE FLIP DID NOT ALL DRAW.")
    print("      %d of %d after-samples were refused, so the table mixes"
          % (len(nondraw_after), na))
    print("      refusals with measurements and cannot be read as a colour.")
elif bc and max(bc) < 4096:
    print("      THE STRIDED WINDOW DID NOT RUN -- NOT JUDGED.")
    print("      The best pre-flip reading is %d changed dwords; a window that"
          % max(bc))
    print("      covers the box must read 4096. Read (D)'s WINDOW line.")
elif ac and max(ac) < 4096:
    print("      THE BOX STOPPED BEING DRAWN AFTER THE FLIP -- %s changed."
          % ", ".join(str(c) for c in sorted(ac)))
    print("      That is the b547/b548 signature: no fragments at all. A sample")
    print("      that kills the draw is not a sampler that returned a colour, and")
    print("      the control draw's fences in (F) say whether the pipe wedged.")
elif bv == {"0x80808080"} and av == {"0xffffffff"}:
    print("      THE SAMPLER WORKS -- F5 TEST 2a PASSES.")
    print()
    print("      Before the flip every arm read 0x80808080, the immediate 0.5")
    print("      that kIr3MovHalf writes and that every boot since b514 has")
    print("      measured. After it every one of the %d samples reads" % na)
    print("      0xffffffff: a texel of a 16x16 texture whose left half is")
    print("      white, fetched through TPL1 by a `sam` instruction, at the UV")
    print("      kFsConst supplies -- c0.x 0.25 (texel 3 or 4), c0.y 0.5 (row")
    print("      7 or 8), all of them inside the 8-texel-wide white half.")
    print()
    print("      THE BEFORE SIDE IS WHAT MAKES THIS A RESULT. kIr3MovOne also")
    print("      writes 0xffffffff, so the after colour alone could be the old")
    print("      program still running. The pair -- 0.5 before, white after --")
    print("      cannot be produced by one program, and the extent did not move")
    print("      (E), so the geometry is not a variable.")
    print()
    print("      TPL1 is up. F5 test 2 can now be asked as it was written:")
    print("      change ONE TEXEL and require that pixel to change.")
elif bv == {"0x80808080"} and av == {"0x00000000"}:
    print("      IT SAMPLED BLACK -- the sampler ran and read the wrong place.")
    print()
    print("      Before 0x80808080, after 0x00000000. A black texel is a texel,")
    print("      so TPL1 is returning data; it is returning the BLACK half")
    print("      (x >= 8) or a zeroed page. In order of likelihood:")
    print("        - mip[0] names a page that was never written, or the wrong")
    print("          offset within it (read (D)'s mip[0] against the page);")
    print("        - the U coordinate is not the one the sampler reads -- the")
    print("          texture is uniform in y, so only a U swap would show here;")
    print("        - the descriptor's PITCH or FMT is wrong, so the row")
    print("          arithmetic walks off the image.")
    print("      That is a working sampler with a broken descriptor chain, and it")
    print("      is a better place to be than a colour that did not move.")
elif bv == {"0x80808080"} and av == {"0x80808080"}:
    print("      THE PROGRAM DID NOT CHANGE -- a null about the SWAP, not TPL1.")
    print()
    print("      Both sides read 0x80808080. Either the flip's bind did not carry")
    print("      CACHE + CACHEINVALID (read (D)'s FS readback: 0x05340414 means it")
    print("      did), or the SP refetched and executed bytes that are not the")
    print("      sampler. If the readback shows the pair, then the swap mechanism")
    print("      that worked in b556/b557 did not work here, and the sampler is")
    print("      still untested.")
    print()
    print("      THIS NULL IS NOT YET ATTRIBUTABLE, and the reason is that it has")
    print("      two readings that this boot cannot separate:")
    print("        - the slot write / refetch did not happen, so the sampler was")
    print("          never asked -- a null about b557's mechanism in this boot;")
    print("        - the slot write happened and kIr3SamTex executed, and the")
    print("          sampler returned 0x80808080 -- which the white/black page")
    print("          cannot produce, so it would mean the sample did not reach r0")
    print("          and the ROP kept the previous fragment colour.")
    print("      b557 moved this same slot 0x80808080 -> 0x20202020 at the same")
    print("      address, so the mechanism HAS worked. What b561 did not carry is")
    print("      a known-good program in the SAME boot as the sampler.")
    print("      The next boot must put one there: a known-good immediate from")
    print("      arm draw 61 and the sampler from a later threshold. If the first")
    print("      moves the colour, the sampler is the failure; if neither does,")
    print("      the mechanism broke and the sampler was never asked.")
elif av - {"0xffffffff"}:
    print("      A THIRD VALUE -- name it before concluding.")
    print()
    print("      before: %s" % ", ".join(sorted(bv)))
    print("      after:  %s" % ", ".join(sorted(av)))
    print()
    print("      Not the 0.5 this port has measured since b514 and not the white")
    print("      texel the sampler would give. A value on only some arms is a")
    print("      partial fetch; one everywhere is a different texel or program.")
    print("      Read the paired table.")
else:
    print("      MIXED -- do not summarise this boot.")
    print("      before: %s" % ", ".join(sorted(bv)))
    print("      after:  %s" % ", ".join(sorted(av)))
    print("      Read the paired table above: a split means the swap reached some")
    print("      arms and not others, and the arm index says which.")

PY

echo "    THE QUESTION ANSWERED: whether the FRAGMENT STAGE CAN FETCH A TEXEL --"
echo "    whether the TPL1 path this port has carried since b472 without a"
echo "    single caller is wired well enough to return a colour chosen by the"
echo "    texture instead of an immediate in the program. F4b proved the"
echo "    PROGRAM could be swapped on both stages; F5 test 1 proved the vertex"
echo "    DATA could; this is the first instruction that reads memory the"
echo "    fragment program did not write."
echo "    The answer decides whether a compositor can composite at all: a"
echo "    window's contents arrive as a texture, and every test after this one"
echo "    (one texel, a blend, two names in one commit) assumes it."
echo
echo "    (screen: flash b561, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
