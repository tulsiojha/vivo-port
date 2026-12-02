#!/bin/bash
#
# b567: F5 TEST 3b -- THE OVERLAP. Two quads, one frame, three regions.
#
# WHERE b566 LEFT IT
#
#   b566 passed F5 test 3a: the RB reads the destination and blends. With a
#   fragment colour of alpha 0.5 over a destination the kernel itself wrote
#   (0xa5a5a5a5), the box became 0x92929292 -- 146.5 per channel, strictly
#   between the two, and the exact prediction. So the RB has a blend path and
#   the composite F5 asks for is now askable.
#
# WHAT b567 ASKS
#
#   The composite is "overlap two quads and the overlap is a blend, not the
#   last quad". b566 proved the blend works when the destination is written by
#   the CPU-side pre-fill; it did NOT prove that a second DRAW's output can be
#   that destination, nor that a clipped second draw lands where it is told.
#   This boot asks both, in one frame, with three regions that must disagree:
#
#     rung 1  arms  1..60   one draw, page B           whole box 0xffff00ff
#     rung 2  arms 61..90   two draws, blend OFF       left 0x8000ff00,
#                                                      right 0xffff00ff
#     rung 3  arms 91..120  two draws, blend ON        left 0x??7f807f,
#                                                      right 0xffff00ff
#
#   Draw 1 is page B (magenta, alpha 1.0) over the whole box. Draw 2 is page A,
#   whose (4,8) texel is green at alpha 0x80, clipped to x < 32 by the screen
#   scissor. So the LEFT HALF is the overlap and the RIGHT HALF is draw 1
#   alone, and one frame carries both.
#
# THE PREDICTION IS COMPUTED PER CHANNEL, NOT TYPED
#
#   R = 0*(128/255) + 255*(127/255) = 127  (0x7f)
#   G = 255*(128/255) + 0*(127/255) = 128  (0x80)
#   B = 0*(128/255) + 255*(127/255) = 127  (0x7f)
#
#   so the mix is 0x??7f807f, and the alpha byte is MASKED because its product
#   does not land on an 8-bit boundary. Averaging the packed dwords instead
#   (0.5*0x8000ff00 + 0.5*0xffff00ff) would predict 0xbf7f807f: a dword is four
#   channels, not a number.
#
# WHAT EACH OUTCOME MEANS
#
#   rung 3 left = 0x??7f807f, right still 0xffff00ff
#       F5 TEST 3b PASSES. The second draw landed, the scissor clipped it to
#       the left half, and the RB mixed it with the first draw's output.
#   rung 3 left = 0x8000ff00
#       THE SECOND QUAD REPLACED THE FIRST -- the exact thing the test exists
#       to exclude. Either the blend did not apply on this rung, or the second
#       draw's fragment alpha is 1.0 (page A's texel is not the green one).
#   rung 3 left = 0xffff00ff
#       THE SECOND DRAW DID NOT LAND AT ALL on the blend rung, though rung 2
#       says it did. That is a rung-dependent failure and it is not a pass.
#   rung 2 left = 0xffff00ff
#       THE SECOND DRAW NEVER LANDED. The scissor clipped everything away (a
#       screen scissor in the wrong coordinate space), or mip[0] did not move
#       back to page A, so draw 2 wrote the same colour as draw 1.
#   rung 2 whole box = 0x8000ff00
#       THE SCISSOR DID NOT CLIP. The right half is the evidence: it is the
#       only region where "draw 2 covered the whole box" is visible.
#   no REGIONS lines at all
#       The overlap never turned on -- read the transitions in (A).
#
# THE INDEPENDENT CHECK, FROM A DIFFERENT INSTRUMENT
#
#   After arm 61 every arm issues TWO drawInto() calls, so there are two
#   `F4b: draw` lines per arm. Draw 2 is clipped to 32 of 64 columns, so its
#   `changed` must be exactly 2048 of 4096 -- the box is pre-filled with
#   0xa5a5a5a5 before every arm draw and `changed` counts dwords that differ
#   from the pre-draw image. A colour that looks right with changed 4096 means
#   the clip did not happen and the right half was overwritten too.
#
# THE PANEL: magenta for a third of the run, magenta with a green left half,
# then magenta with a grey left half. A grey left half is the visible answer.
#
TAG="${1:-b567}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b567-b1.img"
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
    local img="$1" bad=0 dump=/tmp/b567-preflight.strings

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

    # REQUIRED -- every string below is one THIS build prints. b565's preflight
    # demanded a string b564 had printed and would have rejected a correct
    # image; this list is the diff against what b567's own code emits.
    for t in "b567 FS SAMPLER at arm draw %u" \
             "b567 OVERLAP ON at arm draw %u (after %u)" \
             "b567 BLEND ON at arm draw %u (after %u)" \
             "b567 REGIONS box %u r0 c0=0x%08x" \
             "b567 REFUSED at arm draw %u" \
             "MRT0.BLEND_CONTROL 0x%08x" \
             "b567 TEXEL A at dword %u" \
             "b545 FS LEN %u (b544 ran 1) FS OFF %u (was %u)" \
             "b554 DECLARE \"%s\" -> prog %d, %u draw(s) before this name" \
             "b561 TEX page 0x%08x" \
             "sampler/descriptor at " \
             "b558 FLIP BIND at arm draw %u" \
             "b556 CTRL0 readback 0x%08x" \
             "the pair LANDED" \
             "b559 WINDOW %ux%u at stride %u" \
             "b515 read %u LINEARLY" \
             "too small for a %u box at stride %u" \
             "b553 INITIAL PROG %u [%s] expect %08x" \
             "b552 DEFERRED BIND after %u unnamed" \
             "b550 FS OBJ_START = %s 0x%08x (off 0), FS page 0x%08x" \
             "b543 PROG kIr3FsProbeXY" \
             "b542 CONST c0 0x%08x" \
             "histogram: %u distinct in %u changed" \
             "b540 INIT-BIND: %u dwords at %u, fences %u/4" \
             "the program is in the SP's store before any draw" \
             "b533 REPROGRAM %u: RB_CNTL 0x%08x RB_BASE 0x%08x" \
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

    # ABSENT -- the previous boot's unique strings. b566's BLEND line is the
    # one that must be gone: if it is present this is b566's kernel and every
    # REGIONS line below would be a reading of a different experiment.
    for t in "b566 BLEND ON at arm draw %u (after %u)" \
             "b566 FS ONE at arm draw %u (after %u)" \
             "b566 PAGE REFUSED at arm draw %u" \
             "b566 FS SAMPLER at arm draw %u (after %u)" \
             "b565 FS SAMPLER at arm draw %u (after %u)" \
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
             "b561 FS SAMPLER at arm draw %u (after %u)" \
             "b555 FLIP at arm draw %u (after %u)" \
             "b555 FLIP REFUSED at arm draw %u" \
             "b555 FLIP BIND at arm draw %u" \
             "b559 VS FLIP at arm draw %u (after %u)" \
             "b558 VS FLIP at arm draw %u (after %u)" \
             "b560 VS ALT PAGE at arm draw %u (after %u)" \
             "b557 FLIP at arm draw %u (after %u)" \
             "b548 FS PROG kIr3FsPad2XY" \
             "b547 PROG kIr3FsPad2XY" \
             "b541 PAGE: kIr3MovQuarter" \
             "b537 BIND-ONLY" "b539 BIND-ONLY" "b538 BIND-ONLY" \
             "the bind retired with no draw in its submission"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img STILL CONTAINS \"$t\" -- this is the OLD kernel."
            echo "   Do NOT flash it."
            bad=1
        fi
    done

    # A PROGRAM AND A TEXEL ARE NOT STRINGS. Three byte checks:
    #
    #   kIr3SamTex present   the sampler program this boot runs from arm 1
    #   kIr3MovHalf present  still in kOp2FsProgs, so it must be emitted --
    #                        requiring it ABSENT would reject a correct image
    #   the green texel      page A's (4,8) dword, 0x8000ff00, is a data value
    #                        and the whole blend prediction depends on it
    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); sam=struct.pack("<10I",0x00000000,0x20244004,0x00000001,0x20244005,0x00000009,0xa0c01f00,0x00000000,0x03000000,0x00000000,0x00000000); half=struct.pack("<10I",0x3f000000,0x20444000,0x3f000000,0x20444001,0x3f000000,0x20444002,0x3f000000,0x20444003,0x00000000,0x03000000); sys.exit(0 if (sam in d and half in d) else 1)' "$img"; then
        echo "!! $img does not carry kIr3SamTex and kIr3MovHalf as byte arrays."
        echo "   The build did not take. Do NOT flash it."
        bad=1
    fi
    # THE GREEN TEXEL CANNOT BE A BYTE CHECK. It is stored as an immediate, so
    # `0x8000ff00` is a MOVZ/MOVK pair in the code and never four contiguous
    # bytes in the image -- the first version of this preflight demanded exactly
    # that and refused a correct build. The kernel now READS THE DWORD BACK out
    # of the page and prints it, and the string above is the check.
    return $bad
}

echo "=== b567: F5 test 3b -- the overlap is a mix, not the last quad ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: b567's six lines are IN (including the TEXEL A read-back),"
echo "               b566/b565's transitions are ABSENT (proved, not assumed),"
echo "               kIr3SamTex + kIr3MovHalf are IN as bytes, cpus=2 + metal=2,"
echo "               op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
# b567 CHANGES THE KERNEL ONLY. No page, no program, no bind: the overlap is
# one global (the scissor width), one flag (mip[0]) and one dword in the texel.
# So the system partition is the b554 bundle and a sparse system flash would
# buy nothing while risking a partial partition.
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
echo "    rootfs: the b554 bundle is present (the plugin that declares + sweeps)"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot: flash b567, live capture ${LIVE_SECS}s ==="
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

python3 - "$L" <<'PY'
import re, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

MAGENTA = 0xffff00ff
GREEN   = 0x8000ff00

def mix_ok(v):
    # RGB exact, alpha masked: its product does not land on an 8-bit boundary.
    return (v & 0x00ffffff) == 0x007f807f

print()
print("    --- (A) the three transitions ---")
TR = re.compile(r"b567 (FS SAMPLER|OVERLAP ON|BLEND ON) at arm draw (\d+)"
                r"(?: \(after (\d+)\))?")
tr = {}
for l in lines:
    m = TR.search(l)
    if m:
        tr.setdefault(m.group(1), []).append(int(m.group(2)))
for k in ("FS SAMPLER", "OVERLAP ON", "BLEND ON"):
    if k in tr:
        print("      %-11s fired at arm draw %s" % (k, tr[k]))
    else:
        print("      %-11s NEVER FIRED" % k)
ref = [l for l in lines if "b567 REFUSED" in l]
if ref:
    print("      %d REFUSED line(s): the sampler was not installed. First:" % len(ref))
    print("        " + ref[0].strip()[:150])

print()
print("    --- (B) the second draw's fragment, read back out of the page ---")
TX = re.compile(r"b567 TEXEL A at dword (\d+) \(x=(\d+) y=(\d+)\) = 0x([0-9a-f]+)")
texel = None
for l in lines:
    m = TX.search(l)
    if m:
        texel = (int(m.group(1)), int(m.group(2)), int(m.group(3)),
                 int(m.group(4), 16))
        break
if texel is None:
    print("      NO TEXEL READ-BACK LINE. The page was never filled, or the")
    print("      build predates the line -- either way the mix below has no")
    print("      stated source colour.")
elif texel[3] != 0x8000ff00:
    print("      THE TEXEL IS 0x%08x, NOT 0x8000ff00." % texel[3])
    print("      The second draw's fragment is not green at alpha 0x80, so the")
    print("      predicted mix does not apply to this boot.")
else:
    print("      page A dword %u (x=%u y=%u) = 0x%08x -- green, alpha 0x80,"
          % texel[:4])
    print("      read back after the store. This is the second draw's fragment.")

print()
print("    --- (C) the frame, as three regions ---")
RG = re.compile(r"b567 REGIONS box (\d+) r0 c0=0x([0-9a-f]+) c(\d+)=0x([0-9a-f]+) "
                r"c(\d+)=0x([0-9a-f]+) c(\d+)=0x([0-9a-f]+) r(\d+) c0=0x([0-9a-f]+) "
                r"\| blend (\d) overlap (\d)")
rows = []
for l in lines:
    m = RG.search(l)
    if m:
        rows.append({
            "box": int(m.group(1)),
            "c0": int(m.group(2), 16),
            "cA": int(m.group(3)), "vA": int(m.group(4), 16),
            "cB": int(m.group(5)), "vB": int(m.group(6), 16),
            "cC": int(m.group(7)), "vC": int(m.group(8), 16),
            "rN": int(m.group(9)), "vN": int(m.group(10), 16),
            "blend": int(m.group(11)), "overlap": int(m.group(12)),
        })

if not rows:
    print("      NO REGIONS LINES. The overlap never turned on, so this boot")
    print("      has no overlap measurement at all. Read (A).")
else:
    labels = sorted({(r["cA"], r["cB"], r["cC"]) for r in rows})
    print("      %d REGIONS lines; the four probes are columns %s"
          % (len(rows), labels))
    if any(l != (31, 32, 63) for l in labels):
        print("      THE PROBE COLUMNS ARE NOT 31/32/63 -- the split is %u and"
              % rows[0]["cA"])
        print("      the verdict below would read the wrong columns.")
    r2 = [r for r in rows if r["blend"] == 0 and r["overlap"] == 1]
    r3 = [r for r in rows if r["blend"] == 1 and r["overlap"] == 1]
    other = [r for r in rows if not (r["overlap"] == 1)]
    print("      rung 2 (overlap, blend off): %d arms   rung 3 (blend on): %d"
          % (len(r2), len(r3)))
    if other:
        print("      %d REGIONS line(s) with overlap=0 -- the flag is not what"
              % len(other))
        print("      the line reports.")
    for name, seg in (("rung 2", r2), ("rung 3", r3)):
        if not seg:
            continue
        def vals(key):
            return sorted({r[key] for r in seg})
        print()
        print("      %s  left c0   %s" % (name, ", ".join("0x%08x" % v for v in vals("c0"))))
        print("              left c31  %s" % ", ".join("0x%08x" % v for v in vals("vA")))
        print("              right c32 %s" % ", ".join("0x%08x" % v for v in vals("vB")))
        print("              right c63 %s" % ", ".join("0x%08x" % v for v in vals("vC")))
        print("              last row c0 %s" % ", ".join("0x%08x" % v for v in vals("vN")))

print()
print("    --- (D) the two draws per arm, from the draw line ---")
DR = re.compile(r"F4b: draw id (\d+) phys 0x([0-9a-f]+) (\d+)x(\d+) pitch (\d+) "
                r"box (\d+) geom (\d+)x(\d+)/(\d+) fences (\d)/4 changed (\d+)/(\d+) "
                r"box r(-?\d+)-(-?\d+) c(-?\d+)-(-?\d+) outside (\d) first "
                r"0x([0-9a-f]+) (\d+) us")
draws = []
for i, l in enumerate(lines):
    m = DR.search(l)
    if m:
        draws.append({
            "id": int(m.group(1)), "box": int(m.group(6)),
            "fences": int(m.group(10)), "changed": int(m.group(11)),
            "total": int(m.group(12)), "outside": int(m.group(17)),
            "first": int(m.group(18), 16), "line": i,
        })

# The first REGIONS line's position splits the draw lines into "before the
# overlap" and "after it", which is what makes them attributable without an
# arm number on the line.
first_rg = None
for i, l in enumerate(lines):
    if RG.search(l):
        first_rg = i
        break
pre  = [d for d in draws if first_rg is not None and d["line"] < first_rg]
post = [d for d in draws if first_rg is not None and d["line"] > first_rg]

if not draws:
    print("      NO draw lines at all -- the kernel never drew.")
elif first_rg is None:
    # No REGIONS line means no split point: saying "0 before, 0 after" for a
    # capture that has 121 draws is a report about the instrument, not the GPU.
    print("      %d draw lines, but NO REGIONS line to split them on -- every"
          % len(draws))
    print("      draw in this capture is a one-draw arm, so none of them is an")
    print("      overlap and this boot cannot be judged from them.")
else:
    print("      %d draw lines: %d before the first REGIONS line, %d after"
          % (len(draws), len(pre), len(post)))
    # THE SPLIT IS NOT "BEFORE = ONE DRAW PER ARM". The REGIONS line is printed
    # AFTER draw 2 of an arm, so arm 61's OWN two draws land before the first
    # one. Counting them as one-draw arms would report 62 arms in a 60-arm
    # rung and read the overlap's first draw as rung 1's last. So the pair is
    # peeled off when it has the shape a pair has: 4096 then 2048.
    one_draw = pre
    if len(pre) >= 2 and pre[-2]["changed"] == 4096 and pre[-1]["changed"] == 2048:
        one_draw = pre[:-2]
        print("      the last two of those are the overlap's own pair (4096 then")
        print("      2048), so %d arms are the one-draw rung" % len(one_draw))
    if one_draw:
        firsts = {}
        for d in one_draw:
            firsts[d["first"]] = firsts.get(d["first"], 0) + 1
        print("      rung 1 first-dword values: %s"
              % ", ".join("0x%08x x%d" % (k, v) for k, v in sorted(firsts.items())))
        blk = firsts.get(0x00000000, 0)
        if firsts.get(MAGENTA, 0) and blk == 1:
            print("      one black arm (the CONST@128 control) among %d magenta"
                  % firsts[MAGENTA])
    if post:
        # Two lines per arm: the whole box, then the clipped left half.
        ch = {}
        for d in post:
            ch[d["changed"]] = ch.get(d["changed"], 0) + 1
        print("      after the first REGIONS line, changed: %s"
              % ", ".join("%d x%d" % (k, v) for k, v in sorted(ch.items())))
        half = ch.get(2048, 0)
        if half:
            print("      %d draw(s) changed exactly 2048 of 4096 -- half the box,"
                  % half)
            print("      which is the scissor, measured on a second instrument")
        if ch.get(4096, 0) and not half:
            print("      EVERY post-overlap draw changed the WHOLE box: no draw")
            print("      was clipped, so draw 2 overwrote the right half too.")
        bad = [d for d in draws if d["fences"] != 4]
        print("      fences: %d of %d draws retired 4/4%s"
              % (len(draws) - len(bad), len(draws),
                 "" if not bad else " -- %d DID NOT" % len(bad)))
        if bad:
            print("      A draw that did not retire is not a measurement: its")
            print("      colour may be from the previous arm.")
        panics = sum(1 for l in lines if "panic" in l.lower())
        wraps = sum(1 for l in lines if "WRAP at " in l)
        print("      boot health: %d panic line(s), %d ring wrap(s)" % (panics, wraps))

print()
print("      --- VERDICT ---")

def one(seg, key):
    return sorted({r[key] for r in seg})

if not rows:
    print("      NO OVERLAP MEASUREMENT. The overlap never turned on (see (A)),")
    print("      so this boot says nothing about a mix.")
elif texel is None or texel[3] != 0x8000ff00:
    print("      NOT JUDGED: the second draw's source colour is not 0x8000ff00")
    print("      (see (B)), so the predicted mix is not a prediction about this")
    print("      boot. An opaque source would make the overlap the last quad and")
    print("      a PASS here would be an accident of the colour.")
elif not r2 or not r3:
    print("      NOT JUDGED: one rung is empty (rung 2 %d, rung 3 %d)."
          % (len(r2), len(r3)))
elif len(r2) < 5 or len(r3) < 5:
    print("      NOT JUDGED: too few arms (rung 2 %d, rung 3 %d) -- a rung with"
          % (len(r2), len(r3)))
    print("      one sample is not a rung.")
elif one(r2, "c0") != [GREEN] or one(r2, "vA") != [GREEN]:
    print("      THE SECOND DRAW NEVER LANDED (rung 2, blend off).")
    print("      left half c0 %s, c31 %s -- expected 0x8000ff00 in both."
          % (one(r2, "c0"), one(r2, "vA")))
    print("      Either the scissor clipped everything away, or mip[0] did not")
    print("      move back to page A and draw 2 wrote draw 1's colour again.")
elif one(r2, "vB") != [MAGENTA] or one(r2, "vC") != [MAGENTA]:
    print("      THE SCISSOR DID NOT CLIP -- the right half is not draw 1's.")
    print("      right c32 %s, c63 %s -- expected 0xffff00ff in both."
          % (one(r2, "vB"), one(r2, "vC")))
    print("      The whole box is 0x8000ff00, so draw 2 covered it: the screen")
    print("      scissor is not the register that clips in bypass mode, or the")
    print("      split is not in the target's coordinate space.")
elif one(r3, "c0") == [GREEN] or one(r3, "vA") == [GREEN]:
    print("      THE SECOND QUAD REPLACED THE FIRST -- F5 TEST 3b FAILS.")
    print("      With the blend on the left half is still 0x8000ff00, which is")
    print("      exactly the last-quad-wins the test exists to exclude.")
    print("      b566 proved the blend works when the destination is written by")
    print("      the pre-fill; here the destination is a DRAW's output, so the")
    print("      difference is the second draw's fragment alpha -- page A's")
    print("      (4,8) texel is not the green one on this rung.")
elif one(r3, "c0") == [MAGENTA] or one(r3, "vA") == [MAGENTA]:
    print("      THE SECOND DRAW VANISHED ON THE BLEND RUNG -- NOT A PASS.")
    print("      Rung 2 says it landed and rung 3 says it did not, so the only")
    print("      difference between them is the two blend dwords.")
elif not all(mix_ok(v) for v in one(r3, "c0") + one(r3, "vA")):
    print("      THE OVERLAP IS A VALUE THAT IS NOT THE PREDICTED MIX -- name")
    print("      it before building on it.")
    print("      left c0 %s, c31 %s; predicted 0x??7f807f."
          % (one(r3, "c0"), one(r3, "vA")))
elif one(r3, "vB") != [MAGENTA] or one(r3, "vC") != [MAGENTA]:
    print("      THE MIX IS RIGHT AND THE RIGHT HALF MOVED -- NOT A PASS.")
    print("      right c32 %s, c63 %s -- the clipped draw reached past the split."
          % (one(r3, "vB"), one(r3, "vC")))
elif one(r3, "vN") != one(r3, "c0"):
    print("      THE LAST ROW DISAGREES WITH THE FIRST -- NOT A PASS.")
    print("      r63c0 %s against r0c0 %s: the mix is not uniform in y, so the"
          % (one(r3, "vN"), one(r3, "c0")))
    print("      two draws do not cover the same rectangle.")
else:
    print("      THE OVERLAP IS A MIX -- F5 TEST 3b PASSES.")
    print()
    v = one(r3, "c0")[0]
    print("      left half  0x%08x  (R=%02x G=%02x B=%02x, alpha 0x%02x masked)"
          % (v, v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff))
    print("      right half 0x%08x  -- draw 1 alone, untouched by draw 2"
          % MAGENTA)
    print()
    print("      and rung 2 is the control that makes it a blend rather than a")
    print("      colour: the same two draws with the blend off give 0x8000ff00")
    print("      on the left, so the change at rung 3 is the blend and nothing")
    print("      else. The right half is 0xffff00ff in BOTH rungs, so the")
    print("      second draw never reached it -- the scissor clipped it.")
    print()
    print("      THE COMPOSITE F5 ASKS FOR IS NOW MEASURED: two overlapping")
    print("      quads, the overlap is a mix of both, and one frame carries the")
    print("      overlap and the single-draw region side by side.")

PY

echo "    THE QUESTION ANSWERED: whether a second, clipped DRAW's output can be"
echo "    the destination of a blend -- i.e. whether the overlap of two quads is"
echo "    a mix of both and not the last quad. b566 proved the blend path with a"
echo "    CPU-written destination; this boot puts a GPU-written one under it."
echo
echo "    (screen: flash b567, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
