#!/bin/bash
#
# b574: F5 TEST 3b, EIGHTH ATTEMPT -- RE-ARM THE BIND BEFORE THE SECOND DRAW.
#
# WHERE b571/b572 LEFT IT
#
#   Moving the mip table's DESTINATION away from 224 broke the page-B draws:
#   they returned ONE dword over all 4096 pixels -- 0xaa1303e0 at 238,
#   0xdeadbeef (A306_FILL) at 240. Both are junk from a texture fetch at an
#   address that holds no table, and the value changed with the base, so:
#
#     the REGISTER moved the read (otherwise the colour would still be page B);
#     the LOAD did not land anywhere but 224 (both destinations were empty).
#
#   Alignment is not the constraint: 238 is not a multiple of 16, 240 is, and
#   they behave identically.
#
# WHAT b574 CHANGES
#
#   Nothing about the tables. b573's two slots and INDX 0/14 stay exactly as
#   they are; the one addition is that gOP2FsFlipPending is set immediately
#   before draw 2, so draw 2's submission opens with the CACHE|CACHEINVALID
#   bind the flip issues (b556) -- the port's own way of telling the SP that
#   what it cached is stale.
#
#   b573 measured the freeze precisely: every draw returned page B, including
#   the ones whose descriptor said INDX 0, so the second draw read the FIRST
#   draw's slot. Across arms the state does update (b565), so the freeze is
#   per arm, and the thing that is cached per arm is the fetched program.
#
# THE RUNGS (unchanged from b570)
#
#   arms  1..60   one draw, page B over the box      whole box 0xffff00ff
#   arms 61..75   draw 1 RIGHT half, draw 2 left     left one of three
#   arms 76..90   draw 1 whole box, draw 2 left      left 0x8000ff00
#   arms 91..120  + blend on                         left 0x??7f807f
#
# WHAT EACH ANSWER LEADS TO
#
#   page-B draws magenta, left green   INDX is the selector; F5's mechanism is
#                                      complete and rungs B and C decide 3b
#   page-B draws GREEN                 INDX was ignored and both draws read
#                                      slot 0. The 28-unit block landed, so
#                                      the next variable is the descriptor's
#                                      own destination (16)
#   page-B draws junk                  the 28-unit packet was refused: the
#                                      store takes 14 units at 224 and no
#                                      more, and the table is write-once
#
TAG="${1:-b574}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b574-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b574-preflight.strings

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
    for t in "b574 FS SAMPLER at arm draw %u" \
             "b574 OVERLAP ON at arm draw %u (after %u)" \
             "b574 BLEND ON at arm draw %u (after %u)" \
             "b574 REGIONS box %u r0 c0=0x%08x" \
             "mipindx %u/%u" \
             "b574 REFUSED at arm draw %u" \
             "b574 TEXEL A at dword %u" \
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
    for t in "b573 REGIONS box %u r0 c0=0x%08x" \
             "b573 TEXEL A at dword %u" \
             "b573 FS SAMPLER at arm draw %u" \
             "b573 OVERLAP ON at arm draw %u (after %u)" \
             "b573 BLEND ON at arm draw %u (after %u)" \
             "b573 REFUSED at arm draw %u" \
             "b572 REGIONS box %u r0 c0=0x%08x" \
             "b572 TEXEL A at dword %u" \
             "b572 FS SAMPLER at arm draw %u" \
             "b572 OVERLAP ON at arm draw %u (after %u)" \
             "b572 BLEND ON at arm draw %u (after %u)" \
             "b572 REFUSED at arm draw %u" \
             "b571 REGIONS box %u r0 c0=0x%08x" \
             "b571 TEXEL A at dword %u" \
             "b571 FS SAMPLER at arm draw %u" \
             "b571 OVERLAP ON at arm draw %u (after %u)" \
             "b571 BLEND ON at arm draw %u (after %u)" \
             "b571 REFUSED at arm draw %u" \
             "b570 REGIONS box %u r0 c0=0x%08x" \
             "b570 TEXEL A at dword %u" \
             "b570 FS SAMPLER at arm draw %u" \
             "b570 OVERLAP ON at arm draw %u (after %u)" \
             "b570 BLEND ON at arm draw %u (after %u)" \
             "b570 REFUSED at arm draw %u" \
             "b569 REGIONS box %u r0 c0=0x%08x" \
             "b569 TEXEL A at dword %u" \
             "b569 FS SAMPLER at arm draw %u" \
             "b569 OVERLAP ON at arm draw %u (after %u)" \
             "b569 BLEND ON at arm draw %u (after %u)" \
             "b569 REFUSED at arm draw %u" \
             "b568 REGIONS box %u r0 c0=0x%08x" \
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

echo "=== b574: F5 test 3b, eighth attempt -- re-arm before draw 2 ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: b574's lines are IN (including mipindx 0/14 and the TEXEL A"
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
TR = re.compile(r"b574 (FS SAMPLER|OVERLAP ON|BLEND ON) at arm draw (\d+)")
tr = {}
for l in lines:
    m = TR.search(l)
    if m:
        tr.setdefault(m.group(1), []).append(int(m.group(2)))
for k in ("FS SAMPLER", "OVERLAP ON", "BLEND ON"):
    print("      %-11s %s" % (k, ("fired at arm draw %s" % tr[k]) if k in tr
                             else "NEVER FIRED"))

# b574 -- DID THE RE-ARM ACTUALLY HAPPEN? The flip bind is the mechanism
# under test, and a null is unreadable unless its firing is counted: b574 sets
# the flag before every draw 2, so the line must appear once at the flip and
# once per overlap arm.
bind = [int(m.group(1)) for m in
        (re.search(r"b558 FLIP BIND at arm draw (\d+)", l) for l in lines) if m]
print()
print("    --- (A2) the re-arm, counted ---")
print("      b558 FLIP BIND fired %d time(s)%s"
      % (len(bind), "" if bind else "  <-- THE RE-ARM NEVER RAN"))
if bind:
    print("      at arm draws: %s"
          % ", ".join(str(v) for v in bind[:8]) +
          (" ..." if len(bind) > 8 else ""))

print()
print("    --- (B) the second draw's fragment, read back out of the page ---")
TX = re.compile(r"b574 TEXEL A at dword (\d+) \(x=(\d+) y=(\d+)\) = 0x([0-9a-f]+)")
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
RG = re.compile(r"b574 REGIONS box (\d+) r0 c0=0x([0-9a-f]+) c(\d+)=0x([0-9a-f]+) "
                r"c(\d+)=0x([0-9a-f]+) c(\d+)=0x([0-9a-f]+) r(\d+) c0=0x([0-9a-f]+) "
                r"\| blend (\d) overlap (\d) scissor (\d+) mip0 0x([0-9a-f]+) "
                r"mipb 0x([0-9a-f]+) mipindx (\d+)/(\d+)")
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
            "indxA": int(m.group(16)), "indxB": int(m.group(17)),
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
    # b574 -- THE TWO TABLES ARE SUPPOSED TO DIFFER. b573's check called a
    # difference a defect, which is the opposite of what b573 itself built:
    # slot 0 holds page A and slot 14 holds page B, and that is the mechanism.
    # An inherited check that inverts the design would have flagged a correct
    # image, so it is inverted here: equality is the defect.
    if one(seg, "mip0") == one(seg, "mipb"):
        print("      %-18s           mipb %s  <-- THE TWO TABLES ARE THE SAME"
              % ("", ", ".join(sorted({pname(v) for v in one(seg, "mipb")}))))
        print("      %-18s           b574 expects slot 0 = page A and slot 14 ="
              % (""))
        print("      %-18s           page B; equal tables mean the block did not"
              % (""))
        print("      %-18s           carry both pages" % (""))
    # b571: the destinations are the variable, so the line must state them.
    dst = one(seg, "indxA") + one(seg, "indxB")
    if dst != [0, 14]:
        print("      %-18s           mipindx %s  <-- NOT 0/14: this build does"
              % ("", dst))
        print("      %-18s           not carry b573's INDX selector"
              % (""))
    print("      %-18s           expect %s" % ("", expect))

if not rows:
    print("      NO REGIONS LINES. Read (A).")
else:
    print("      %d REGIONS lines in %d group(s): %s"
          % (len(rows), len(groups),
             ", ".join("scissor %d/blend %d" % k for k in sorted(groups))))
    print()
    A = groups.get((32, 0), [])
    B = groups.get((0, 0), [])
    C = groups.get((0, 1), [])
    show("A split1", A, "left one of 0x8000ff00 / 0xffff00ff / 0xa5a5a5a5")
    show("B unclipped", B, "left 0x8000ff00, right 0xffff00ff")
    show("C blend", C, "left 0x??7f807f, right 0xffff00ff")
    other = [k for k in groups if k not in ((32, 0), (0, 0), (0, 1))]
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

A5 = 0xa5a5a5a5

def counts(seg, key):
    c = {}
    for r in seg:
        c[r[key]] = c.get(r[key], 0) + 1
    return c

def dom(seg, key):
    c = counts(seg, key)
    if not c:
        return None, 0, len(seg)
    v = max(c, key=lambda k: c[k])
    return v, c[v], len(seg)

judged = False
if not rows:
    print("      NO OVERLAP MEASUREMENT. The overlap never turned on (see (A)),")
    print("      so this boot says nothing about a mix.")
elif not A:
    print("      NOT JUDGED: the three-colour rung is missing. Groups seen:")
    print("      %s" % (sorted(groups),))
else:
    av, an, atot = dom(A, "c0")
    print("      rung A (draw 1 = right half only): the left half is %s"
          % hx(av))
    print("      in %d of %d arms; the rest are %s"
          % (an, atot,
             ", ".join("%s x%d" % (hx(k), v) for k, v in sorted(counts(A, "c0").items())
                       if k != av)))
    print()

    # b571 -- THE RIGHT HALF IS PART OF THE ANSWER. The left half says what
    # draw 2 sampled; the right half says what draw 1 (page B) sampled, and in
    # this boot that is where the destination shows itself. b571's first
    # verdict read only c0, called the rung "still page B", and would have
    # reported "the destination is not the cache key" for a frame in which the
    # page-B draw had stopped returning page B's colour entirely.
    rights = [r for r in A if r["c0"] not in (A5, 0x00000000)]
    rvals = sorted({r["vB"] for r in rights} | {r["vC"] for r in rights})
    weird = [v for v in rvals if v not in (MAGENTA, GREEN) and not mix_ok(v)]

    if weird:
        print("      THE PAGE-B DRAW RETURNED A VALUE THAT IS NOT A COLOUR.")
        print()
        for v in weird:
            n = sum(1 for r in rights if r["vB"] == v or r["vC"] == v)
            print("      right half %s in %d of %d arms -- one dword repeated"
                  % (hx(v), n, len(rights)))
            print("      over every pixel of the half, which is what a sampler")
            print("      returns when it fetches from an address that holds no")
            print("      texture.")
        print()
        print("      So the REGISTER moved the read: had the sampler still read")
        print("      224 it would have returned page B's 0xffff00ff, which is")
        print("      what b568-b570 measured. And the table at the new base was")
        print("      never written, so the LOAD did not arrive there.")
        print()
        print("      The read follows BASETABLEPTR; the load does not follow it.")
        print("      That is a sharper statement than b570's null and it is the")
        print("      one the next boot has to separate: alignment of the base,")
        print("      or a load that only ever accepts 224. If 240 is junk")
        print("      too, the load's destination is fixed and the selector is")
        print("      TEX_CONST_2.INDX -- the reference's own.")
        judged = False
    elif av == A5:
        print("      DRAW 2 PRODUCED NO FRAGMENTS AT ALL.")
        print()
        print("      The left half still holds the 0xa5a5a5a5 pre-fill in %d of" % an)
        print("      %d arms, so nothing draw 2 wrote reached the target -- not" % atot)
        print("      page A, not page B, nothing. The colour is exonerated: the")
        print("      table, the packet and the page are all irrelevant to a draw")
        print("      that never rasterises.")
        print()
        print("      And draw 1 DID land (the right half is 0xffff00ff), so a")
        print("      second submission in the same arm is not the problem by")
        print("      itself. What separates draw 2 from draw 1 is now the only")
        print("      thing left: the stream draw 2 is built from.")
    elif av == MAGENTA:
        print("      STILL PAGE B, AND THE RE-ARM DID NOT CHANGE IT.")
        print()
        print("      The left half is draw 1's colour in %d of %d arms even though" % (an, atot))
        print("      draw 1 never covered it, so the fragments are draw 2's and")
        print("      they carry page B's texel -- while the block holds page A in")
        print("      slot 0 (mip0) and page B in slot 14 (mipb), and draw 2's")
        print("      descriptor says INDX 0.")
        print()
        print("      So the freeze is not the program fetch: invalidating it did")
        print("      not make the SP re-read the descriptor. What is left is the")
        print("      SOURCE of the state -- the constant page, whose address is")
        print("      the same for both draws and which the CPU rewrites in")
        print("      between. b569 moved the offset inside that page and this")
        print("      boot moves the invalidation; neither is the key. The next")
        print("      variable is a SECOND constant page, one per draw -- b565's")
        print("      \"a SECOND allocation\" applied to the state instead of the")
        print("      texture.")
        judged = False
    elif av == GREEN and GREEN in one(A, "vB"):
        # b573 -- BOTH HALVES GREEN IS NOT A PASS. If the descriptor's INDX is
        # ignored, every draw reads slot 0, which is page A: draw 2 paints the
        # left green (a pass by the left half alone) and draw 1 paints the
        # right green too. The right half is the falsifier, and without it this
        # branch would call a boot with no selection at all "complete".
        print("      BOTH HALVES ARE PAGE A: THE SELECTOR WAS IGNORED.")
        print()
        print("      Draw 2's green on the left would be a pass on its own; the")
        print("      right half is also 0x8000ff00, so draw 1 read slot 0 as")
        print("      well. The 28-dword block did land -- slot 0 holds page A,")
        print("      the value the load carried -- so the next variable is the")
        print("      DESCRIPTOR's destination (16), not the table's.")
        judged = False
    elif av == GREEN:
        print("      DRAW 2 LANDED AND SAMPLED PAGE A, AND DRAW 1 STILL SAMPLED")
        print("      PAGE B -- INDX IS THE SELECTOR, AND F5's MECHANISM IS COMPLETE.")
        print()
        print("      The left half is page A's green and the right half is page B's")
        print("      magenta, from ONE invariant 28-dword block: the two draws")
        print("      differ only in the descriptor's INDX. That is the reference's")
        print("      own arrangement, and it needed the load to stop moving.")
        print("      Rungs B and C decide the test itself.")
        judged = True
    else:
        print("      THE LEFT HALF IS SOMETHING ELSE -- name it before reading")
        print("      anything downstream: %s" % hx(av))

    if judged:
        bv, bn, btot = dom(B, "c0") if B else (None, 0, 0)
        cv, cn, ctot = dom(C, "c0") if C else (None, 0, 0)
        print()
        if not B:
            print("      NOT JUDGED: the unclipped rung is missing (see (C)).")
            judged = False
        elif bv != GREEN:
            print("      THE UNCLIPPED RUNG IS NOT GREEN (left %s in %d of %d arms)."
                  % (hx(bv), bn, btot))
            print("      Rung A proves the draw lands when draw 1 is confined to the")
            print("      right half; with draw 1 covering the whole box the same")
            print("      second draw leaves %s. The variable between the two rungs" % hx(bv))
            print("      is what the second draw writes OVER, not its scissor.")
            judged = False
        elif not C:
            print("      NOT JUDGED: no blend rung (see (C)).")
            judged = False
        elif cv == GREEN:
            print("      THE SECOND QUAD REPLACED THE FIRST -- F5 TEST 3b FAILS.")
            print("      The overlap is 0x8000ff00, the last-quad-wins the test")
            print("      excludes, so the blend did not apply on the overlap.")
            judged = False
        else:
            # b571 -- THE BLEND RUNG IS JUDGED ON THE ARMS THAT DREW. b570 had
            # two frames in this rung with the whole box still at 0xa5a5a5a5,
            # and demanding magenta on the right half in THOSE would refuse a
            # correct pass for an arm that produced no fragments at all. They
            # are excluded BY NAME and counted in the line below, so a rung of
            # nothing cannot pass: `Cmix` must be non-empty and must be most
            # of the rung.
            Cmix = [r for r in C if mix_ok(r["c0"])]
            Cnone = [r for r in C if r["c0"] in (A5, 0x00000000)]
            if not Cmix:
                print("      NO BLEND ARM PRODUCED THE MIX (left %s)." % hx(cv))
                print("      Rung B says the draw lands, so the two blend dwords")
                print("      are implicated rather than the draw.")
                judged = False
            elif len(Cnone) > len(C) // 2:
                print("      MOST OF THE BLEND RUNG DREW NOTHING (%d of %d arms)."
                      % (len(Cnone), len(C)))
                print("      That is a draw fault, not a blend result.")
                judged = False
            elif any(r["vB"] != MAGENTA for r in Cmix):
                print("      THE MIX IS RIGHT AND THE RIGHT HALF MOVED -- NOT A PASS.")
                print("      right c32 %s." % ", ".join(
                    hx(v) for v in sorted({r["vB"] for r in Cmix})))
                judged = False
            else:
                print("      THE OVERLAP IS A MIX -- F5 TEST 3b PASSES.")
                print()
                print("      left half  %s  (R=%02x G=%02x B=%02x, alpha 0x%02x masked)"
                      % (hx(cv), cv & 0xff, (cv >> 8) & 0xff, (cv >> 16) & 0xff,
                         (cv >> 24) & 0xff))
                print("      right half 0xffff00ff -- draw 1 alone, untouched")
                if Cnone:
                    print("      %d of %d blend arms drew nothing and are excluded"
                          % (len(Cnone), len(C)))
                    print("      from the right-half check, named rather than assumed")
                    print("      away: left %s."
                          % ", ".join(hx(v) for v in sorted({r["c0"] for r in Cnone})))
                print()
                print("      Three rungs, three mechanisms, each with its own region:")
                print("      the draw lands (A), the two draws compose (B), and the RB")
                print("      mixes the second with the first (C).")

PY

echo "    THE QUESTION ANSWERED: whether a second, clipped DRAW's output can be"
echo "    the destination of a blend -- i.e. whether the overlap of two quads is"
echo "    a mix of both and not the last quad. b566 proved the blend path with a"
echo "    CPU-written destination; this boot puts a GPU-written one under it."
echo
echo "    (screen: flash b567, bands OFF, LIVE ${LIVE_SECS}s)"
echo "    (run reached its capture; leaving the phone as it is)"
