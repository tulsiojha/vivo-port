#!/bin/bash
#
# b569: F5 TEST 3b, THIRD ATTEMPT -- TWO MIP TABLES.
#
# WHERE b568 LEFT IT
#
#   b568 ran the separator and answered b567's ambiguity, then exposed a
#   sharper one. With the second draw UNCLIPPED and the mip table read back
#   AFTER it, every one of the 60 REGIONS lines printed
#
#     scissor 0/32   mip0 0x91b78000     <- page A, the selected page
#
#   and every one of them was magenta, which is page B's colour. Draw 1 read
#   page B with a table saying B (so the table DOES follow the flag between
#   arms); draw 2 read page B with a table saying A. The CPU did its part and
#   the load did not reach the SP.
#
#   "Draw 2 wrote page B" and "draw 2 wrote nothing" are still the same colour
#   here, so b569 does not try to separate those. It changes the thing that is
#   known to be wrong: the load packet.
#
# WHAT b569 CHANGES
#
#   Two mip tables at two addresses (const+280 and const+336). Both hold the
#   SELECTED page, so a load that arrives always delivers the right value; what
#   differs between the two draws of an arm is the packet's SOURCE ADDRESS.
#
#   That is b435/b557's law one level up -- a rewrite at an address the part has
#   already read is a null. b568 sent the same address, offset and count twice
#   and only the content behind it changed, which is precisely the case that
#   law says will not arrive.
#
# THE PREDICTION
#
#   rung A (unclipped, page A) turns 0x8000ff00
#       the source address was the variable: the state load had been dropped,
#       and the fix is this one line. Then B and C decide F5.
#   rung A stays 0xffff00ff
#       the packet is not the variable, and the second draw is not rasterising
#       at all -- the next witness is `outside`, which counts dwords changed
#       OUTSIDE the box and does not depend on any colour.
#
# THE FRAME STILL CARRIES ITS VARIABLES
#
#   every REGIONS line ends with `scissor %u mip0 0x%08x mipb 0x%08x`. mip0 and
#   mipb are the two tables; if they disagree the "one expression, two copies"
#   claim is false and the selection is being written twice with different
#   values.
#
TAG="${1:-b569}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b569-b1.img"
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
    local img="$1" bad=0 dump=/tmp/b569-preflight.strings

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

    # REQUIRED -- every string below is one THIS build prints. b565's
    # preflight demanded a string b564 had printed and would have rejected a
    # correct image; this list is the diff against what b568's own code emits.
    for t in "b569 FS SAMPLER at arm draw %u" \
             "b569 OVERLAP ON at arm draw %u (after %u)" \
             "b569 BLEND ON at arm draw %u (after %u)" \
             "b569 REGIONS box %u r0 c0=0x%08x" \
             "b569 REFUSED at arm draw %u" \
             "b569 TEXEL A at dword %u" \
             "MRT0.BLEND_CONTROL 0x%08x" \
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

    # ABSENT -- b567's tags. If any is present this is b567's kernel, whose
    # REGIONS line has no scissor or mip0 field and whose second draw was
    # clipped in every arm, so the separator would not exist.
    for t in "b568 REGIONS box %u r0 c0=0x%08x" \
             "b568 TEXEL A at dword %u" \
             "b568 FS SAMPLER at arm draw %u" \
             "b568 OVERLAP ON at arm draw %u (after %u)" \
             "b568 BLEND ON at arm draw %u (after %u)" \
             "b568 REFUSED at arm draw %u" \
             "b567 REGIONS box %u r0 c0=0x%08x" \
             "b567 TEXEL A at dword %u" \
             "b567 FS SAMPLER at arm draw %u" \
             "b567 OVERLAP ON at arm draw %u (after %u)" \
             "b567 BLEND ON at arm draw %u (after %u)" \
             "b567 REFUSED at arm draw %u" \
             "b566 BLEND ON at arm draw %u (after %u)" \
             "b566 FS ONE at arm draw %u (after %u)" \
             "b566 PAGE REFUSED at arm draw %u" \
             "b566 FS SAMPLER at arm draw %u (after %u)" \
             "b565 FS SAMPLER at arm draw %u (after %u)" \
             "b565 TEXEL B at arm draw %u (after %u)" \
             "b564 FS SAMPLER at arm draw %u (after %u)" \
             "b563 FS SAMPLER at arm draw %u (after %u)" \
             "b562 FS SAMPLER at arm draw %u (after %u)" \
             "b561 FS SAMPLER at arm draw %u (after %u)" \
             "b555 FLIP at arm draw %u (after %u)" \
             "b558 VS FLIP at arm draw %u (after %u)" \
             "b560 VS ALT PAGE at arm draw %u (after %u)" \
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

echo "=== b569: F5 test 3b, third attempt -- two mip tables ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: b569's six lines are IN (including the TEXEL A read-back),"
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

# The two page addresses, from the lines that NAME them, so a mip0 value can be
# reported as "page A" or "page B" instead of an address the reader must match.
pageA = pageB = None
m = re.search(r"b561 TEX page 0x([0-9a-f]+)", text)
if m:
    pageA = int(m.group(1), 16)
m = re.search(r"mip\[0\] <- page B 0x([0-9a-f]+)", text)
if m:
    pageB = int(m.group(1), 16)

def pname(v):
    if v is None:
        return "not printed"
    if pageA is not None and v == pageA:
        return "page A (0x%08x)" % v
    if pageB is not None and v == pageB:
        return "page B (0x%08x)" % v
    return "0x%08x (neither page)" % v

def hx(v):
    return "0x%08x" % v

print()
print("    --- (A) the three transitions ---")
TR = re.compile(r"b569 (FS SAMPLER|OVERLAP ON|BLEND ON) at arm draw (\d+)")
tr = {}
for l in lines:
    m = TR.search(l)
    if m:
        tr.setdefault(m.group(1), []).append(int(m.group(2)))
for k in ("FS SAMPLER", "OVERLAP ON", "BLEND ON"):
    print("      %-11s %s" % (k, ("fired at arm draw %s" % tr[k]) if k in tr
                             else "NEVER FIRED"))

print()
print("    --- (B) the second draw's fragment, read back out of the page ---")
TX = re.compile(r"b569 TEXEL A at dword (\d+) \(x=(\d+) y=(\d+)\) = 0x([0-9a-f]+)")
texel = None
for l in lines:
    m = TX.search(l)
    if m:
        texel = (int(m.group(1)), int(m.group(2)), int(m.group(3)),
                 int(m.group(4), 16))
        break
if texel is None:
    print("      NO TEXEL READ-BACK LINE.")
elif texel[3] != 0x8000ff00:
    print("      THE TEXEL IS %s, NOT 0x8000ff00." % hx(texel[3]))
else:
    print("      page A dword %u (x=%u y=%u) = 0x%08x -- green, alpha 0x80"
          % texel)

print()
print("    --- (C) the frame, grouped by the two variables ---")
RG = re.compile(r"b569 REGIONS box (\d+) r0 c0=0x([0-9a-f]+) c(\d+)=0x([0-9a-f]+) "
                r"c(\d+)=0x([0-9a-f]+) c(\d+)=0x([0-9a-f]+) r(\d+) c0=0x([0-9a-f]+) "
                r"\| blend (\d) overlap (\d) scissor (\d+) mip0 0x([0-9a-f]+) "
                r"mipb 0x([0-9a-f]+)")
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
            "scissor": int(m.group(13)), "mip0": int(m.group(14), 16),
            "mipb": int(m.group(15), 16),
        })

groups = {}
for r in rows:
    groups.setdefault((r["scissor"], r["blend"]), []).append(r)

def one(seg, key):
    return sorted({r[key] for r in seg})

def show(name, seg, expect):
    if not seg:
        print("      %-18s MISSING" % name)
        return
    print("      %-18s %d arms   left c0 %s" % (name, len(seg),
          ", ".join(hx(v) for v in one(seg, "c0"))))
    print("      %-18s           left c31 %s   right c32 %s   right c63 %s"
          % ("", ", ".join(hx(v) for v in one(seg, "vA")),
             ", ".join(hx(v) for v in one(seg, "vB")),
             ", ".join(hx(v) for v in one(seg, "vC"))))
    print("      %-18s           mip0 %s"
          % ("", ", ".join(sorted({pname(v) for v in one(seg, "mip0")}))))
    if one(seg, "mip0") != one(seg, "mipb"):
        print("      %-18s           mipb %s  <-- THE TWO TABLES DISAGREE"
              % ("", ", ".join(sorted({pname(v) for v in one(seg, "mipb")}))))
    print("      %-18s           expect %s" % ("", expect))

if not rows:
    print("      NO REGIONS LINES. Read (A).")
else:
    print("      %d REGIONS lines in %d group(s): %s"
          % (len(rows), len(groups),
             ", ".join("scissor %d/blend %d" % k for k in sorted(groups))))
    print()
    A = groups.get((0, 0), [])
    B = groups.get((32, 0), [])
    C = groups.get((32, 1), [])
    show("A unclipped", A, "whole box 0x8000ff00 -- the separator")
    show("B clipped", B, "left 0x8000ff00, right 0xffff00ff")
    show("C clipped+blend", C, "left 0x??7f807f, right 0xffff00ff")
    other = [k for k in groups if k not in ((0, 0), (32, 0), (32, 1))]
    if other:
        print()
        print("      OTHER GROUPS: %s -- a scissor/blend pair this boot does"
              % (other,))
        print("      not predict. Name them before reading the table.")

print()
print("    --- (D) the draw lines, and the boot ---")
DR = re.compile(r"F4b: draw id (\d+) phys 0x([0-9a-f]+) (\d+)x(\d+) pitch (\d+) "
                r"box (\d+) geom (\d+)x(\d+)/(\d+) fences (\d)/4 changed (\d+)/(\d+) "
                r"box r(-?\d+)-(-?\d+) c(-?\d+)-(-?\d+) outside (\d) first "
                r"0x([0-9a-f]+) (\d+) us")
draws = []
for l in lines:
    m = DR.search(l)
    if m:
        draws.append({"changed": int(m.group(11)), "first": int(m.group(18), 16),
                      "fences": int(m.group(10)), "total": int(m.group(12))})
if not draws:
    print("      NO draw lines at all -- the kernel never drew.")
else:
    firsts = {}
    for d in draws:
        firsts[d["first"]] = firsts.get(d["first"], 0) + 1
    print("      %d draws; first-dword values: %s"
          % (len(draws), ", ".join("%s x%d" % (hx(k), v)
                                   for k, v in sorted(firsts.items()))))
    ch = {}
    for d in draws:
        ch[d["changed"]] = ch.get(d["changed"], 0) + 1
    print("      changed counts: %s"
          % ", ".join("%d x%d" % (k, v) for k, v in sorted(ch.items())))
    bad = [d for d in draws if d["fences"] != 4]
    print("      fences: %d of %d retired 4/4%s"
          % (len(draws) - len(bad), len(draws),
             "" if not bad else " -- %d DID NOT" % len(bad)))
    # A panic is not a "panicreport": the BSR lines carry the word in a service
    # name, and counting them made b567's verdict report five panics in a boot
    # that had none.
    panics = sum(1 for l in lines
                 if "panic" in l.lower() and "panicreport" not in l.lower())
    wraps = sum(1 for l in lines if "WRAP at " in l)
    print("      boot health: %d panic line(s) (panicreport excluded), %d wrap(s)"
          % (panics, wraps))

print()
print("      --- VERDICT ---")

if not rows:
    print("      NO OVERLAP MEASUREMENT. The overlap never turned on (see (A)),")
    print("      so this boot says nothing about a mix.")
elif texel is None or texel[3] != 0x8000ff00:
    print("      NOT JUDGED: the second draw's source colour is not 0x8000ff00")
    print("      (see (B)), so the predicted mix is not about this boot.")
elif not A:
    print("      NOT JUDGED: the UNCLIPPED rung is missing, so b567's ambiguity")
    print("      is still unresolved. Groups seen: %s" % (sorted(groups),))
elif GREEN not in one(A, "c0"):
    # The separator's signal is the PRESENCE of green, not a uniform rung: the
    # sweep repeats a CONST@128 control every 15th arm, so every rung contains
    # a legitimate black value and a uniformity test rejects a correct boot.
    if MAGENTA in one(A, "c0"):
        mip = one(A, "mip0")
        print("      THE PAGE SWITCH DOES NOT REACH THE SECOND DRAW.")
        print("      With the second draw UNCLIPPED the box is still draw 1's")
        print("      magenta, so the scissor is innocent and b567's null is the")
        print("      page. And the table says which half is wrong:")
        print()
        print("        mip0 after draw 2: %s"
              % ", ".join(sorted({pname(v) for v in mip})))
        if mip == [pageB]:
            print()
            print("      THE TABLE STILL NAMES PAGE B. gOP2TexB = false did not")
            print("      reach the mip table, so draw 2 fetched draw 1's texels.")
            print("      The flag is read in drawPrepare(); look for a path that")
            print("      writes m[0] before this draw and overwrites it after.")
        elif mip == [pageA]:
            print()
            print("      THE TABLE NAMES PAGE A, BOTH TABLES AGREE, AND THE")
            print("      SECOND DRAW STILL WROTE PAGE B.")
            print()
            print("      This boot sent a DIFFERENT source address for the two")
            print("      draws, so the load packet was not the variable: the")
            print("      state load is not what was dropped. What is left is")
            print("      that the second draw does not rasterise at all -- and")
            print("      no colour can separate that from 'it wrote the same")
            print("      colour', so the next witness must not be a colour.")
            print("      `outside` is one: it counts dwords changed OUTSIDE the")
            print("      box, so a second draw moved off the box reports itself")
            print("      whatever page it reads.")
        else:
            print()
            print("      The table names NEITHER page. Read the value.")
    else:
        print("      THE UNCLIPPED SECOND DRAW WROTE SOMETHING ELSE -- name it")
        print("      before reading anything downstream.")
        print("      left c0 %s, expected 0x8000ff00."
              % ", ".join(hx(v) for v in one(A, "c0")))
elif one(A, "vC") != [GREEN]:
    print("      THE UNCLIPPED DRAW DID NOT COVER THE WHOLE BOX -- NOT A")
    print("      SEPARATOR. right c63 %s, expected 0x8000ff00."
          % ", ".join(hx(v) for v in one(A, "vC")))
elif not B:
    print("      NOT JUDGED: the clipped rung is missing (see (C)).")
elif one(B, "c0") != [GREEN]:
    print("      THE SCISSOR DISCARDS EVERYTHING.")
    print("      Rung A proves the second draw lands unclipped; with the scissor")
    print("      at 32 px the left half is still %s."
          % ", ".join(hx(v) for v in one(B, "c0")))
    print("      So the screen scissor is not a framebuffer clip in bypass mode:")
    print("      its coordinates are in another space, or 0x2074 is not the")
    print("      register that clips here.")
elif one(B, "vB") != [MAGENTA]:
    print("      THE SCISSOR DID NOT CLIP -- right c32 %s, expected 0xffff00ff."
          % ", ".join(hx(v) for v in one(B, "vB")))
elif not C:
    print("      NOT JUDGED: no blend rung (see (C)).")
elif one(C, "c0") == [GREEN]:
    print("      THE SECOND QUAD REPLACED THE FIRST -- F5 TEST 3b FAILS.")
    print("      The overlap is 0x8000ff00, the last-quad-wins the test excludes.")
elif one(C, "c0") == [MAGENTA]:
    print("      THE SECOND DRAW VANISHED ON THE BLEND RUNG -- NOT A PASS.")
elif not all(mix_ok(v) for v in one(C, "c0") + one(C, "vA")):
    print("      THE OVERLAP IS A VALUE THAT IS NOT THE PREDICTED MIX.")
    print("      left c0 %s; predicted 0x??7f807f."
          % ", ".join(hx(v) for v in one(C, "c0")))
elif one(C, "vB") != [MAGENTA]:
    print("      THE MIX IS RIGHT AND THE RIGHT HALF MOVED -- NOT A PASS.")
    print("      right c32 %s." % ", ".join(hx(v) for v in one(C, "vB")))
else:
    print("      THE OVERLAP IS A MIX -- F5 TEST 3b PASSES.")
    print()
    v = one(C, "c0")[0]
    print("      left half  %s  (R=%02x G=%02x B=%02x, alpha 0x%02x masked)"
          % (hx(v), v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff))
    print("      right half 0xffff00ff -- draw 1 alone, untouched by draw 2")
    print()
    print("      and the separator is what makes it readable: the SAME second")
    print("      draw unclipped gives a green box (rung A), clipped gives a")
    print("      green left half (rung B), and blended gives the mix (rung C).")
    print("      One frame, three mechanisms, each with its own region.")

PY

echo "    THE QUESTION ANSWERED: whether a second, clipped DRAW's output can be"
echo "    the destination of a blend -- i.e. whether the overlap of two quads is"
echo "    a mix of both and not the last quad. b566 proved the blend path with a"
echo "    CPU-written destination; this boot puts a GPU-written one under it."
echo
echo "    (screen: flash b567, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
