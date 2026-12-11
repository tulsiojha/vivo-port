#!/bin/bash
#
# b556: THE ONE INVALIDATION THE PORT NEVER SET -- CACHE + CACHEINVALID
#
# WHERE b555 LEFT IT
#
#   b555 closed F4b-2a's mechanism and drew a conclusion from it: three
#   different physical addresses (page A with new bytes, page C with fo2's
#   program, page B with 0.125) were put in force after the first fetch, by a
#   bind of its own that retired 4/4 and by eight self-re-binding slots, and
#   the read-back did not move by one dword. "One fragment program per boot."
#
# WHY THAT CONCLUSION HAS A HOLE
#
#   fd3 changes fragment programs between draws as a matter of course: one
#   fd3_program_emit per draw, one SP_FS_OBJ_START reloc per program, and for
#   a 5-instruction shader it invalidates nothing. So on real a3xx silicon
#   this is not a per-boot property -- which means the latch is a property of
#   the STATE THIS PORT WRITES, and the reference names the bit.
#
#   adreno_common.xml, enum a3xx_instrbuffermode:
#
#       BUFFER => execute out of state memory
#       CACHE  => use available state memory as local cache
#       NOTE that when CACHE mode, also set CACHEINVALID flag!
#
#   a3xx.xml SP_FS_CTRL_REG0 (0x22e0): bit 1 = INSTRBUFFERMODE,
#   bit 2 = CACHEINVALID. This file has written bit 1 set and bit 2 clear
#   since b343 -- BUFFER, no invalidation -- and b405's CACHE arm cleared bit 1
#   WITHOUT setting bit 2, which is the half of the pair the note warns about.
#   So "the fetch is cached and nothing clears it" has only ever been measured
#   in a configuration where nothing asked for it to be cleared.
#
# WHAT b556 CHANGES -- ONE VARIABLE: THE MODE BITS
#
#   kernel   OP2GPU8916   op2_fs_ctrl0_mode(): from the flip on, every write of
#                         SP_FS_CTRL_REG0 carries CACHE (bit 1 clear) +
#                         CACHEINVALID (bit 2 set), in stateProbe()'s block and
#                         in op2_c3_shader_bind(). In the sweep only the bind
#                         is reached -- see the note under THE TRAP below.
#            OP2GPU8916   the flip still declares page B (0.125) at arm draw
#                         61 -- unchanged from b555, which is the CONTROL: it
#                         already showed that page B alone moves nothing.
#            OP2GPU8916   the flip bind now READS BACK SP_FS_CTRL_REG0 and
#                         prints it, so "the write was ignored" and "the write
#                         arrived and the fetch still did not move" are
#                         different findings. A null is only about the mode if
#                         the mode landed.
#   plugin   UNCHANGED. The bundle that declares fo1 and sweeps 8x15 is the one
#            b554/b555 measured; the rootfs is checked for it before anything
#            runs.
#
#   Nothing else moves: same page A and its per-draw rewrite, same offset 0,
#   same length 5, same constants, same declare, same initialiser, same arms,
#   same CMDLINE (op2_gpu=2047, metal=2). Arm 13 keeps its own fd3-order bind,
#   which writes BUFFER for that one draw -- it did before this boot too, and
#   it is one of fifteen arms.
#
# WHAT EACH OUTCOME MEANS (pre-registered)
#
#   after == 0x20202020 (or 0x1f1f1f1f), before == 0x80808080
#       THE LATCH IS THE INSTRUCTION CACHE, NOT THE BOOT. CACHEINVALID made
#       the SP refetch from the address that was already declared, so a driver
#       CAN change fragment programs mid-run, and b555's "property of the part"
#       is withdrawn.
#
#   after == before == 0x80808080, readback says the pair LANDED
#       The invalidation reaches the register and not the fetch. "One program
#       per boot" then survives its last documented counter-example, and the
#       only routes left are structural.
#
#   after == before == 0x80808080, readback says the pair did NOT land
#       NOT JUDGED about the cache: the mode never got to the SP. Read the
#       readback line first; this is an instrument failure, not a null.
#
#   after == a value never seen before (not 80808080, not 20202020/1f1f1f1f)
#       Name it before concluding. In the reference, CACHE mode executes a
#       different copy (state memory, top-of-buffer offset), so a third value
#       is a statement about which copy ran rather than about the cache.
#
#   FLIP BIND fences != 4/4, or the draws after it stop writing
#       The mode change wedged the CP -- which is itself an answer about
#       whether a driver may switch modes mid-run on this part.
#
# THE TRAP THIS BOOT IS BUILT AROUND
#
#   b555's verdict read a null off a configuration that had never asked for
#   the invalidation and called it a property of the part. The instrument this
#   boot adds is the readback: without it a null would again be ambiguous
#   between "the mode was ignored" and "the mode arrived and the fetch did not
#   move". The flip line prints the arm draw and the mode, the first drawing
#   submission after it prints the mode bits it wrote, and the flip bind prints
#   the register it read back -- all three before any colour is read.
#
TAG="${1:-b556}"
LIVE_SECS="${2:-720}"
RECOVERY="out/recovery-b1.img"
IMG="out/b556-b1.img"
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
             "b555 FLIP at arm draw %u (after %u)" \
             "b555 PAGE B 0x%08x holds kIr3MovEighth" \
             "b555 DECL page B 0x%08x in the drawing submission" \
             "b555 FLIP BIND at arm draw %u" \
             "b555 FLIP REFUSED at arm draw %u" \
             "b556 MODE CACHE|CACHEINVALID from this arm on" \
             "b556 DECL CACHE|CACHEINVALID in the drawing submission" \
             "b556 CTRL0 readback 0x%08x" \
             "the pair LANDED" \
             "the pair did NOT land" \
             "page B holds 0.125" \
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
    # b555 -- PAGE B'S PROGRAM IS A DATA ARRAY, so `strings` cannot see it.
    # The first two dwords (0.125, mov r0.x) are the build's fingerprint: a
    # stale image carries no 0x3e000000 anywhere and this fails.
    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); n=struct.pack("<2I",0x3e000000,0x20444000); sys.exit(0 if n in d else 1)' "$img"; then
        echo "!! $img does not carry kIr3MovEighth (0.125) -- the build did not"
        echo "   take, or this is b554's image. Do NOT flash it."
        bad=1
    fi
    for t in "b476 parts %u" "b527 PIPE at %u" "b529 WRAP PIPE"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still contains the deleted pad string \"$t\"."; bad=1
        fi
    done
    return $bad
}

echo "=== b556: is the latch the cache? CACHE + CACHEINVALID ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight (kernel-only round): the b555 FLIP/PAGE B/DECL strings are"
echo "               IN the image, the 0.125 program is IN as bytes, b554's"
echo "               DECLARE and b552's DEFERRED BIND are still IN (unchanged"
echo "               code), cpus=2 + metal=2, op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
# b555 CHANGES THE KERNEL ONLY. The plugin is the bundle b554 measured, and the
# system partition on the device is the one b554's full flash wrote (183 s, 40
# OKAY, capture 700 s), so a sparse system flash would buy nothing and would
# risk a partial partition for a change it does not carry. The rootfs is still
# CHECKED below -- a kernel that declares page B against a bundle that never
# declares would produce a flip line with no arm table behind it.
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

echo "=== boot: flash b556, live capture ${LIVE_SECS}s ==="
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
echo "    --- (D) the two binds: the init one, and the flip's ---"
python3 - "$L" <<'PY'
import re, sys
from collections import Counter

text = open(sys.argv[1], "r", errors="replace").read()

INIT = re.compile(r"b540 INIT-BIND: (\d+) dwords at (\d+), fences (\d)/4, wrap (\d+)")
FIRST = re.compile(r"b540 INIT-BIND STEP 1: room for (\d+) dwords, wptr (\d+) rptr "
                   r"(\d+), first draw is \((\w+)\)")
FLIPB = re.compile(r"b555 FLIP BIND at arm draw (\d+): OBJ_START 0x([0-9a-f]{8}), "
                   r"(\d+) dwords at (\d+), fences (\d)/4, wrap (\d+)")
FLIP = re.compile(r"b555 FLIP at arm draw (\d+) \(after (\d+)\): FS OBJ_START "
                  r"0x([0-9a-f]{8}) -> 0x([0-9a-f]{8})")
DECL = re.compile(r"b555 DECL page B 0x([0-9a-f]{8}) in the drawing submission")
PAGEB = re.compile(r"b555 PAGE B 0x([0-9a-f]{8}) holds kIr3MovEighth 0\.125 "
                   r"\(dwords ([0-9a-f]{8}) ([0-9a-f]{8})\), page A 0x([0-9a-f]{8})")
REFUSED = re.compile(r"b555 FLIP REFUSED at arm draw (\d+)")

pb = PAGEB.findall(text)
print("      PAGE B -- allocated once, written once, never rewritten:")
if pb:
    phys, d0, d1, pa = pb[0]
    print("        0x%s holds %s %s (0.125 = mov r0.x), page A 0x%s"
          % (phys, d0, d1, pa))
    print("        Its bytes are a constant of the boot, so a change in the")
    print("        read-back below cannot be explained by them.")
else:
    print("        NONE. The second page was never allocated; read the refusal")
    print("        line before reading anything else.")

fl = FLIP.findall(text)
print()
print("      THE FLIP:")
if fl:
    n, after, old, new = fl[0]
    print("        set at arm draw %s (threshold %s): 0x%s -> 0x%s"
          % (n, after, old, new))
else:
    print("        NEVER FIRED. No address was changed, so this boot answers")
    print("        nothing about per-boot vs per-address.")
rf = REFUSED.findall(text)
if rf:
    print("        REFUSED at arm draw %s: no page B to declare." % rf[0])

dc = DECL.findall(text)
print()
print("      THE stateProbe() DECLARATION -- AND WHY IT CANNOT FIRE HERE:")
if dc:
    print("        the first probe stream after the flip wrote OBJ_START 0x%s" % dc[0])
else:
    print("        NONE, and that is EXPECTED, not a failure: stateProbe() is the")
    print("        F4b-1 probe, and it is not in the path the sweep draws")
    print("        through. The only writers of SP_FS_OBJ_START in a DRAWING")
    print("        submission are the bind and the eight slots' own re-bind, and")
    print("        the table below shows both of them carrying page B.")

fb = FLIPB.findall(text)
print()
print("      THE FLIP'S OWN BIND:")
if fb:
    for n, addr, dw, start, fences, wrap in fb:
        print("        arm draw %s: %s dwords at %s, OBJ_START 0x%s, "
              "fences %s/4, wrap %s" % (n, dw, start, addr, fences, wrap))
    print()
    if all(f[4] == "4" for f in fb):
        print("        IT RETIRED 4/4. Page B is in the SP's store before the")
        print("        next draw, so a null in the table is about the address")
        print("        and not about a submission that never ran.")
    else:
        print("        IT DID NOT RETIRE. The draws may still declare page B,")
        print("        but nothing loaded it -- read (C) for whether they wrote.")
else:
    print("        NONE. Either the flip never fired or the ring was full at")
    print("        that moment; the ring-full line says which.")

# b556 -- THE MODE BITS. This section exists because a null is only about the
# cache if the mode reached the SP: the readback is what separates "the write
# was ignored" from "the write arrived and the fetch did not move".
MODE = re.compile(r"b556 MODE CACHE\|CACHEINVALID from this arm on")
MODE_DECL = re.compile(r"b556 DECL CACHE\|CACHEINVALID in the drawing "
                       r"submission \(mode bits 0x([0-9a-f]{8})\)")
MODE_RB = re.compile(r"b556 CTRL0 readback 0x([0-9a-f]{8}): instrbuffer (\w+) "
                     r"\(bit1=(\d+)\) cacheinvalid bit2=(\d+) -- (.*)")
mode_seen = MODE.findall(text)
md = MODE_DECL.findall(text)
mr = MODE_RB.findall(text)
print()
print("      THE MODE BITS -- CACHE (bit 1 clear) + CACHEINVALID (bit 2):")
if not mode_seen:
    print("        THE FLIP NEVER ANNOUNCED A MODE. The kernel is b555's or the")
    print("        flip did not fire; the table below is then a b555 repeat.")
else:
    if md:
        print("        the first drawing submission after the flip wrote mode "
              "bits 0x%s" % md[0])
        print("        (bit1=0 CACHE, bit2=1 CACHEINVALID -- %s)"
              % ("as intended" if md[0] == "00000004" else "NOT the pair"))
    else:
        print("        no drawing submission printed the mode bits, so no draw")
        print("        after the flip is known to have carried them.")
    if mr:
        for val, ib, b1, b2, tail in mr:
            print("        register readback 0x%s: %s, bit1=%s bit2=%s -- %s"
                  % (val, ib, b1, b2, tail.strip()))
        if all(b1 == "0" and b2 == "1" for _, _, b1, b2, _ in mr):
            print()
            print("        THE PAIR IS IN THE REGISTER. A null below is therefore")
            print("        a statement about the FETCH, not about the write.")
        else:
            print()
            print("        THE PAIR IS NOT IN THE REGISTER. Whatever the colours")
            print("        below say, the mode did not reach the SP.")
    else:
        print("        NO READBACK LINE. The flip bind did not reach its own")
        print("        read, so whether the mode landed is unknown.")

# b555 -- THE EIGHT SLOTS THAT RE-BIND THEMSELVES. Before the flip they name
# arm 3's page; after it they must name page B, or the "after" column would be
# a mixture of two addresses and the paired table could not be read.
RB = re.compile(r"FS re-bind \(arm (\d+)\) objoff 0x([0-9a-f]{8}) objstart "
                r"0x([0-9a-f]{8})")
# Split the capture at the flip line ONCE. Many of these lines are byte
# identical across passes, so anything that locates a line by its text would
# always find the first copy and classify it wrongly.
_cut = text.find("b555 FLIP at arm draw")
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
FLIP = re.compile(r"b555 FLIP at arm draw (\d+) \(after (\d+)\)")
FLIPB = re.compile(r"b555 FLIP BIND at arm draw (\d+): OBJ_START 0x([0-9a-f]{8}), "
                   r"(\d+) dwords at (\d+), fences (\d)/4")
PAGEB = re.compile(r"b555 PAGE B 0x([0-9a-f]{8}) holds")
REFUSED = re.compile(r"b555 FLIP REFUSED at arm draw (\d+)")
PAGEB_VALS = {"0x20202020", "0x1f1f1f1f"}
MODE_RB = re.compile(r"b556 CTRL0 readback 0x([0-9a-f]{8}): instrbuffer (\w+) "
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
print("      arm   before (page A declared)      after (page B declared)")
for a in sorted(set(before) | set(after)):
    print("      %-3d   %-30s %s" % (a, fmt(before[a]), fmt(after[a])))
print()

bad_after = [r for v in after.values() for r in v if r[1] != "1" or r[3] == 0]
print("      after-samples that did not draw or did not write: %d" % len(bad_after))

bv = {r[0] for v in before.values() for r in v}
av = {r[0] for v in after.values() for r in v}
print("      values before: %s" % (", ".join(sorted(bv)) or "(none)"))
print("      values after:  %s" % (", ".join(sorted(av)) or "(none)"))
print()
print("      --- VERDICT ---")

if not before and not after:
    print("      NO ARM LINES. Nothing was measured; this boot answers nothing.")
elif flip is None:
    total = nb + na
    print("      THE FLIP NEVER FIRED.")
    if refused:
        print("      It was refused at arm draw %s for want of page B, so the" % refused)
        print("      address was never changed: this is a build or allocation")
        print("      failure, not a measurement.")
    elif total >= 61:
        print("      %d arm draws reached the kernel and not one printed a flip"
              % total)
        print("      line. A kernel that HAS the flip prints it at arm draw 61, so")
        print("      this log is from a build without it (b554 or earlier) -- NOT")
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
    print("      The drawing submission may still have declared page B; read (D)")
    print("      for the ring-full line before reading the table above.")
elif any(f[4] != "4" for f in flipb):
    print("      THE FLIP'S BIND DID NOT RETIRE (fences %s/4)." % flipb[0][4])
    print("      The instrument failed, not the hypothesis: b537/b539 retired")
    print("      this exact submission 4/4 eight times and b552 once more. The")
    print("      table above is then 'what a draw that declares page B produces',")
    print("      which is not the question this boot asked.")
elif bad_after:
    print("      THE DRAWS AFTER THE FLIP DID NOT ALL WRITE.")
    print("      %d of %d after-samples did not draw or changed no dword, so the"
          % (len(bad_after), na))
    print("      colours above are not a measurement of a program (b514/b515).")
elif av and av <= PAGEB_VALS and not (av & bv):
    print("      THE LATCH IS THE INSTRUCTION CACHE, NOT THE BOOT.")
    print()
    print("      Before the flip the arms drew %s. After it -- with the same "
          "address that b555 already showed was inert, but with "
          "SP_FS_CTRL_REG0 carrying CACHE (bit 1 clear) and CACHEINVALID "
          "(bit 2 set) -- they drew %s."
          % (", ".join(sorted(bv)), ", ".join(sorted(av))))
    print()
    print("      So the SP DOES refetch when the cached copy is invalidated, and")
    print("      b555's conclusion is withdrawn: the one-program-per-boot")
    print("      behaviour was the state this port wrote (BUFFER, no")
    print("      invalidation), not a property of the part. A driver CAN change")
    print("      fragment programs between draws -- declare the address, then")
    print("      invalidate -- and F4b-2a's remaining work is bookkeeping.")
elif av == bv and any(b1 == "0" and b2 == "1" for _, _, b1, b2, _ in moderb):
    print("      THE INVALIDATION REACHES THE REGISTER AND NOT THE FETCH.")
    print()
    print("      SP_FS_CTRL_REG0 read back as CACHE + CACHEINVALID (see (D)), so")
    print("      the mode did arrive; page B was declared by the bind and by the")
    print("      drawing submission; and all %d post-flip samples still drew %s,"
          % (na, ", ".join(sorted(av))))
    print("      exactly what the %d before the flip drew." % nb)
    print()
    print("      b555's null therefore survives its one remaining objection: it")
    print("      was not a test of a configuration that never asked for the")
    print("      cache to be cleared. Both documented modes -- BUFFER, and CACHE")
    print("      with CACHEINVALID -- now fail to move the program after the")
    print("      first fetch. What is left is structural: a second pipe or")
    print("      context, or a re-init of this one.")
elif av == bv and moderb:
    print("      NOT JUDGED -- THE MODE NEVER REACHED THE SP.")
    print()
    print("      The register read back %s, not CACHE + CACHEINVALID, so this"
          % (" / ".join("0x" + r[0] for r in moderb)))
    print("      boot did not test the invalidation. The colours above are a")
    print("      b555 repeat and say nothing about the cache.")
elif av == bv:
    print("      NOT JUDGED -- NO READBACK LINE.")
    print()
    print("      The flip bind never reached its own register read, so whether")
    print("      the mode landed is unknown and a null here is ambiguous.")
elif av - bv:
    print("      A THIRD VALUE -- name it before concluding.")
    print()
    print("      before: %s" % ", ".join(sorted(bv)))
    print("      after:  %s" % ", ".join(sorted(av)))
    print()
    print("      Neither the old program nor page B's. In the reference, CACHE")
    print("      mode executes a different copy (state memory at a top-of-buffer")
    print("      offset), so this is a statement about WHICH COPY ran -- read")
    print("      the paired table arm by arm before writing it down.")
else:
    print("      MIXED -- do not summarise this boot.")
    print("      before: %s" % ", ".join(sorted(bv)))
    print("      after:  %s" % ", ".join(sorted(av)))

PY

echo "    THE QUESTION ANSWERED: whether b555's per-boot latch is a property"
echo "    of the part or of the state this port writes. SP_FS_CTRL_REG0 has"
echo "    carried BUFFER with CACHEINVALID clear since b343; from arm draw 61"
echo "    it carries the reference's documented pair -- CACHE + CACHEINVALID --"
echo "    while OBJ_START names page B (0.125). b555 is the control: page B"
echo "    alone moved nothing, so a movement here is the invalidation."
echo
echo "    (screen: flash b556, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
