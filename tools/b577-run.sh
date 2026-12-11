#!/bin/bash
#
# b577: F5 TEST 3b -- CARRY THE PAGE ON THE PATH THAT IS MEASURED LIVE.
#
# WHERE b576 LEFT IT
#
#   The texture DESCRIPTOR (TEX_CONST_0..3) is a latched register file. INDX
#   (b573), SWIZ_X (b575) and the transport (b576) all fail to reach a second
#   draw, and drawInto() kicks and waits per draw, so the latch is not the
#   submission boundary. Meanwhile b565 moved mip[0] from page A to page B at
#   draw 91 of the same boot and the colour followed white -> magenta.
#
#   A MEMORY STRUCTURE IS LIVE. A LATCHED REGISTER IS NOT.
#
# WHAT b577 CHANGES -- ONE THING
#
#   The page moves onto the mip table, and the descriptor is PINNED so that it
#   cannot be a variable:
#
#     TEX_CONST_2.INDX   14 on both draws (b576 moved it; it did not land)
#     TEX_CONST_0.SWIZ_X identity on both draws (the probe is REMOVED -- b576
#                        could not separate "does not reach" from "inert", and
#                        an unmeasured field is a liability, not a probe)
#     slot 14's mip[0]   page B on draw 1, page A on draw 2  <- the variable
#
#   The descriptor is byte-identical on both draws of every arm. If the left
#   half changes colour, the only thing that can have changed it is the table
#   content.
#
# THE FRAME
#
#   Draw 1 paints the WHOLE box from page B (magenta, opaque). Draw 2 paints
#   x < 32 from PAGE A (green at alpha 0x80). The right half is therefore
#   draw 1 alone -- the control -- and the left half is draw 2 composited over
#   draw 1, which is the overlap F5 test 3b is named for. b570-b576 clipped
#   draw 1 to x >= 32; that was right for "does the descriptor reach draw 2"
#   and wrong for this, because a blend needs draw 1's output underneath.
#
# THE RUNGS
#
#   arms  1.. 60   one draw, whole box, page B        0xffff00ff
#   arms 61.. 90   two draws, page A on draw 2, NO blend
#                  left 0x8000ff00 if the table is live, magenta if latched
#   arms 91..120   the same two draws WITH blend
#                  left 0x7f807f if live (THE MIX -- F5 test 3b passes)
#
#   Rung 61..90 exists so the blend is not confounded with the page: a mix
#   proves nothing if the two draws never sampled different pages.
#
TAG="${1:-b577}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b577-b1.img"

FB="./tools/platform-tools/fastboot"
[[ -x "$FB" ]] || FB="fastboot"

fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

# b543: `[ -n "$out" ]` called host noise a device. Require the mode word the
# format actually carries, and print what was rejected.
wait_fastboot() {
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
    local img="$1" bad=0 dump=/tmp/b577-preflight.strings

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

    # REQUIRED -- every string below is one THIS build prints, diffed against
    # b577's own code. The b565 defect was a required string inherited from the
    # previous boot that the new one had replaced.
    #
    # NOT here, deliberately: "SS_DIRECT" / "SS_INDIRECT". b577 deletes the
    # TRANSPORT rung, so those words no longer appear.
    local t
    for t in "b577 REGIONS arm %u blend %u" \
             "b577 OVERLAP ON at arm draw %u" \
             "b577 FS SAMPLER at arm draw %u" \
             "b577 BLEND ON at arm draw %u" \
             "mipb1 0x%08x" "IDENTITY" "DESC-MOVED" \
             "b558 FLIP BIND at arm draw %u" \
             "b561 TEX page 0x%08x" \
             "b556 CTRL0 readback 0x%08x" \
             "b559 WINDOW %ux%u at stride %u" \
             "too small for a %u box at stride %u" \
             "histogram: %u distinct in %u changed" \
             "b540 INIT-BIND: %u dwords at %u, fences %u/4" \
             "msm8916 scanout ON %ux%u stride=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the required string \"$t\" -- the build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done

    # ABSENT -- ONLY the lines b577 renamed or removed. "b574 TEXEL A" and
    # "b574 REFUSED" are still in this build; requiring those absent would
    # reject a CORRECT image, which is the b565 defect in the other direction.
    for t in "b576 REGIONS arm %u tr %u" \
             "b576 OVERLAP ON at arm draw %u" \
             "b576 TRANSPORT %s at arm draw %u" \
             "b576 FS SAMPLER at arm draw %u" \
             "SWIZ-PAGE" "STALE-PAGE"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is not b577's code."
            bad=1
        fi
    done

    if (( bad )); then
        return 1
    fi
    echo "    preflight: b577's lines are IN (REGIONS arm/blend, OVERLAP ON,"
    echo "               FS SAMPLER, BLEND ON, mipb1, IDENTITY)"
    echo "               the b576 REGIONS/OVERLAP/TRANSPORT/SAMPLER lines and"
    echo "               the SWIZ-PAGE probe are ABSENT"
    echo "               cpus=2 + metal=2, op2_gpu=2047 with SYSMEM clear"
    return 0
}

echo "=== b577: F5 test 3b, eleventh attempt -- the page rides the mip table ==="
if [[ ! -f "$IMG" ]]; then
    echo "!! $IMG does not exist. Build first."; exit 2
fi
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

# SKIP_ROOTFS: this round changes the KERNEL only. The plugin bundle is the one
# b554 installed and nothing here needs a new rootfs.
for f in tools/op2metal/build.sh; do
    if [[ ! -x "$f" ]]; then
        echo "!! $f is missing"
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

echo "=== boot: flash b577, live capture ${LIVE_SECS}s ==="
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

MAGENTA = 0xffff00ff          # page B's (4,8) texel, opaque
GREEN   = 0x8000ff00          # page A's (4,8) texel, alpha 0x80
PREFILL = 0xa5a5a5a5
BLANK   = 0x00000000
# The mix is computed per channel over magenta with src_alpha = 128/255:
#   R = B = 255*(127/255) = 127 = 0x7f,  G = 255*(128/255) = 128 = 0x80
# Both terms are exact (255 divides), so RGB cannot depend on RB rounding.
# Alpha is NOT exact -- 128^2/255^2 does not land on an 8-bit boundary -- so
# the comparison masks it.
MIX_RGB = 0x007f807f

def hx(v):
    return "0x%08x" % v

def rgb(v):
    return v & 0x00ffffff

# THE EXPECTED DESCRIPTOR, COMPUTED FIELD BY FIELD FROM a3xx.xml. A predicted
# register word must be computed, not typed: b566 predicted MRT0.BLEND_CONTROL
# by hand, dropped one field, and the kernel was right.
TILE_MODE_LINEAR, SRGB_OFF = 0, 0
SWIZ_X_IDENTITY = 0
SWIZ_Y, SWIZ_Z, SWIZ_W = 1, 2, 3
MIPLVLS_ONE, MSAATEX_1X = 0, 0
TFMT_8_8_8_8, NOCONVERT_OFF, TEX_2D = 0x33, 0, 1

def texconst0(swiz_x):
    return ((TILE_MODE_LINEAR & 3) << 0 |
            (SRGB_OFF & 1) << 2 |
            (swiz_x & 7) << 4 |
            (SWIZ_Y & 7) << 7 |
            (SWIZ_Z & 7) << 10 |
            (SWIZ_W & 7) << 13 |
            (MIPLVLS_ONE & 0xf) << 16 |
            (MSAATEX_1X & 3) << 20 |
            (TFMT_8_8_8_8 & 0x7f) << 22 |
            (NOCONVERT_OFF & 1) << 29 |
            (TEX_2D & 3) << 30)

WANT = texconst0(SWIZ_X_IDENTITY)

print()
print("    --- (A) the transitions, as fired ---")
TR = re.compile(r"b577 (FS SAMPLER|OVERLAP ON|BLEND ON) at arm draw (\d+)")
tr = {}
for l in lines:
    m = TR.search(l)
    if m:
        tr.setdefault(m.group(1), []).append(int(m.group(2)))
for k in ("FS SAMPLER", "OVERLAP ON", "BLEND ON"):
    print("      %-11s %s" % (k, ("fired at arm draw %s" % tr[k]) if k in tr
                             else "NEVER FIRED"))
blocked = []
if "OVERLAP ON" not in tr:
    print("      !! the overlap never armed -- every frame is one draw and the")
    print("         page never moved. NOTHING below is a result.")
    blocked.append("no overlap")
if "BLEND ON" not in tr:
    print("      !! the blend never armed -- rung 2 is missing and the")
    print("         overlap can only be read as 'last quad wins'.")
    blocked.append("no blend")

# ---------------------------------------------------------------------------
# (B) the flip bind must fire ONCE: b574's per-arm re-arm was removed in b575
#     and is still gone.
# ---------------------------------------------------------------------------
bind = [int(m.group(1)) for m in
        (re.search(r"b558 FLIP BIND at arm draw (\d+)", l) for l in lines) if m]
print()
print("    --- (B) b574's re-arm, counted (b574 read 61) ---")
print("      b558 FLIP BIND fired %d time(s) at arm draws %s"
      % (len(bind), bind[:6] if bind else "(none)"))
if len(bind) == 1:
    print("      the re-arm is GONE: one bind for the flip, none per arm")
elif len(bind) == 0:
    print("      !! the flip's own bind did not fire either")
    blocked.append("no flip bind")
else:
    print("      !! MORE THAN ONE: b574's re-arm is still in this build")
    blocked.append("re-arm present")

# ---------------------------------------------------------------------------
# (C) the descriptor PINNED, and the one variable compared on both sides.
# ---------------------------------------------------------------------------
RE_ = re.compile(r"b577 REGIONS arm (\d+) blend (\d) box (\d+) "
                 r"c0=(0x[0-9a-f]+) c(\d+)=(0x[0-9a-f]+) c(\d+)=(0x[0-9a-f]+) "
                 r"desc (0x[0-9a-f]+) (\S+) mipb1 (0x[0-9a-f]+) "
                 r"mipb (0x[0-9a-f]+)")
arms = []
for l in lines:
    m = RE_.search(l)
    if m:
        arms.append(dict(arm=int(m.group(1)), blend=int(m.group(2)),
                         left=int(m.group(4), 16),
                         c31=int(m.group(6), 16),
                         c32=int(m.group(8), 16),
                         desc=int(m.group(9), 16), tag=m.group(10),
                         mipb1=int(m.group(11), 16),
                         mipb=int(m.group(12), 16)))

# The two page addresses, taken from the log's OWN declarations -- not assumed.
pageA = None
m = re.search(r"b561 TEX page 0x([0-9a-f]+)", text)
if m:
    pageA = int(m.group(1), 16)
pageB = None
m = re.search(r"b577 FS SAMPLER .*?page B 0x([0-9a-f]+)", text, re.S)
if m:
    pageB = int(m.group(1), 16)

print()
print("    --- (C) the descriptor pinned, and the page pair compared ---")
print("      %d REGIONS line(s) parsed" % len(arms))
print("      want desc 0x%08x (TEX_CONST_0 recomputed field by field,"
      % WANT)
print("                   SWIZ_X = IDENTITY: the probe is REMOVED)")
print("      page A (b561 TEX page) %s   page B (b577 FS SAMPLER) %s"
      % (hx(pageA) if pageA is not None else "(not in log)",
         hx(pageB) if pageB is not None else "(not in log)"))

writer_ok = bool(arms) and pageA is not None and pageB is not None
if not arms:
    print("      !! none. The verdict has nothing to read.")
    blocked.append("no REGIONS")
else:
    bad_desc = [a for a in arms if a["desc"] != WANT or a["tag"] != "IDENTITY"]
    if bad_desc:
        b = bad_desc[0]
        print("      !! descriptor MOVED at arm %u: desc %s, flag %s -- the pin"
              % (b["arm"], hx(b["desc"]), b["tag"]))
        print("         failed, so the boot has more than one variable.")
        writer_ok = False
        blocked.append("descriptor not pinned")
    else:
        print("      descriptor IDENTITY on %d/%d line(s) -- pinned, as"
              % (len(arms), len(arms)))
        print("      intended: byte-identical on both draws")

    if pageA is None or pageB is None:
        print("      !! one of the two page addresses is not in the log, so")
        print("         the pair below cannot be compared. WRITER finding.")
        blocked.append("page addresses absent")
    else:
        b1 = [a for a in arms if a["mipb1"] != pageB]
        b2 = [a for a in arms if a["mipb"] != pageA]
        print("      slot 14 on draw 1 == page B on %d/%d line(s)"
              % (len(arms) - len(b1), len(arms)))
        print("      slot 14 on draw 2 == page A on %d/%d line(s)"
              % (len(arms) - len(b2), len(arms)))
        if b1 or b2:
            bad = (b1 or b2)[0]
            print("      !! first mismatch at arm %u: mipb1 %s mipb %s"
                  % (bad["arm"], hx(bad["mipb1"]), hx(bad["mipb"])))
            print("         -- the page this boot moves is not where it thinks")
            print("         it is, so no colour below can be attributed to it.")
            writer_ok = False
            blocked.append("page pair wrong")

# ---------------------------------------------------------------------------
# (D) THE FRAME. Single-draw control first, then the two overlap rungs.
# ---------------------------------------------------------------------------
print()
print("    --- (D) the frame, rung by rung ---")
ONE = re.compile(r"draw id 2 .*?box r0-63 c0-63 outside \d+ first (0x[0-9a-f]+)")
# ONLY the arm draws. Every draw in the boot prints this shape -- the F4b
# control draws (0x80808080) and F4b-1's surface draws included -- so a scan of
# the whole capture mixes populations and calls a correct boot broken. The
# arm loop starts at the FS SAMPLER transition, so the slice is the marker.
mk = None
for i, l in enumerate(lines):
    if re.search(r"b577 FS SAMPLER at arm draw", l):
        mk = i
        break
one = ([int(m.group(1), 16) for m in
        (ONE.search(l) for l in lines[mk:]) if m] if mk is not None else [])
control_ok = False
if one:
    # A frame where NEITHER draw landed is not a control failure: it is an arm
    # the GPU skipped, and it is named rather than folded in (b575's defect).
    dead = [v for v in one if v in (BLANK,)]
    good = sum(1 for v in one if v == MAGENTA)
    control_ok = (good + len(dead) == len(one))
    print("      rung 0 (single draw, arms 1..60): %d/%d frame(s) read %s"
          % (good, len(one) - len(dead), hx(MAGENTA)))
    if dead:
        print("      %d frame(s) read 0x00000000 (no draw landed) -- excluded,"
              % len(dead))
        print("      not counted against the control")
    if not control_ok:
        other = sorted({v for v in one if v not in (MAGENTA, BLANK)})
        print("      !! %d did not: %s -- the control is not uniform, so the"
              % (len(one) - good - len(dead),
                 ", ".join(hx(v) for v in other)))
        print("         baseline this boot needs is missing.")
        blocked.append("single-draw control moved")
else:
    print("      rung 0 (single draw): no draw line -- the control was not")
    print("      measured in this boot")
    blocked.append("no single-draw control")

if not arms:
    print("      (no overlap frames)")
else:
    # A frame where BOTH halves are the same non-result is an arm the GPU
    # skipped -- neither draw landed. b577 met two shapes of it: 0x00000000
    # (the surface was never written at all) and 0xa5a5a5a5 (the pre-fill
    # survived, so both draws were lost). Folding either into a rung makes a
    # skipped arm look like a colour finding; b575's four blanks did exactly
    # that to its control set. They are named and excluded, and the exclusion
    # is printed so a boot with many of them cannot pass as clean.
    dead = [a for a in arms if (a["left"] == BLANK and a["c32"] == BLANK) or
            (a["left"] == PREFILL and a["c32"] == PREFILL)]
    live = [a for a in arms if a not in dead]
    if dead:
        print("      no-draw frames, by arm: %s"
              % ", ".join("%d(%s)" % (a["arm"], hx(a["left"])) for a in dead))
        print("        -- neither draw landed in these arms; excluded from the")
        print("           rungs and NOT a null about the page")

    for rung, label in ((0, "NO blend, arms 61..90 -- the page alone"),
                        (1, "BLEND, arms 91..120 -- F5 test 3b")):
        rs = [a for a in live if a["blend"] == rung]
        print()
        print("      rung %d -- %s: %d frame(s)" % (rung, label, len(rs)))
        if not rs:
            print("        !! no frames in this rung: the two halves of the")
            print("           test were not both measured.")
            blocked.append("rung %d empty" % rung)
            continue
        groups = {}
        for a in rs:
            groups.setdefault((a["left"], a["c32"]), []).append(a)
        for (lv, rv), g in sorted(groups.items(), key=lambda kv: -len(kv[1])):
            print("        left %s  right %s   x%d  arms %s%s"
                  % (hx(lv), hx(rv), len(g),
                     ",".join(str(x["arm"]) for x in g[:4]),
                     " ..." if len(g) > 4 else ""))
        lefts = {a["left"] for a in rs}
        rights = {a["c32"] for a in rs}
        print()
        if rights == {MAGENTA}:
            print("        control  right half 0xffff00ff -- draw 1 is page B,")
            print("                 INDX 14, identity swizzle")
        elif rights == {GREEN}:
            print("        control  the right half is GREEN -- draw 1 sampled")
            print("                 PAGE A, i.e. the table is ONE DRAW LATE")
        else:
            print("        control  MOVED: right half is %s"
                  % ", ".join(hx(v) for v in sorted(rights)))

        if not control_ok:
            print("        NO VERDICT  the single-draw control moved (see")
            print("                    above): every colour below is being")
            print("                    compared against a baseline this boot")
            print("                    does not have.")
            continue
        if rung == 0:
            if rights == {GREEN}:
                print("        VERDICT  THE TABLE IS ONE DRAW LATE. Draw 1 of")
                print("                 arm N used arm N-1's draw-2 table, so")
                print("                 the CONTROL is page A. Readable only")
                print("                 because the control is printed.")
            elif rights == {MAGENTA} and lefts == {GREEN}:
                print("        VERDICT  THE MIP TABLE IS LIVE WITHIN AN ARM.")
                print("                 Draw 2 sampled page A with the")
                print("                 descriptor byte-identical to draw 1's.")
                print("                 The page is carried by the TABLE, not")
                print("                 by the latched descriptor.")
            elif rights == {MAGENTA} and lefts == {MAGENTA}:
                print("        VERDICT  THE TABLE IS LATCHED WITHIN AN ARM TOO.")
                print("                 Both halves are page B with slot 14")
                print("                 pointing at page A, so the whole")
                print("                 texture state is per-ARM, not per-field,")
                print("                 and the next variable is what an arm")
                print("                 boundary does that a draw does not.")
            elif lefts == {PREFILL}:
                print("        VERDICT  DRAW 2 PRODUCED NO FRAGMENTS. The")
                print("                 pre-fill survived, so the page was never")
                print("                 sampled -- not a table finding.")
            elif rights != {MAGENTA}:
                print("        NO VERDICT  the control moved and is not the")
                print("                    one-draw-late shape either (see above)")
            else:
                print("        VERDICT  A VALUE THAT IS NOT ONE OF THE FOUR.")
                print("                 left %s. Report it as it is; do not"
                      % ", ".join(hx(v) for v in sorted(lefts)))
                print("                 round it into a branch.")
            continue

        # rung 1: the blend. THIS is F5 test 3b.
        if not control_ok:
            print("        NO VERDICT  the single-draw control moved.")
        elif not writer_ok:
            print("        NO VERDICT  the page pair or the pin failed (see (C))")
            print("                    -- the frame cannot be attributed.")
        elif rights == {GREEN}:
            print("        VERDICT  ONE DRAW LATE (see the control) -- the mix")
            print("                 below is draw 2 over its OWN previous")
            print("                 frame, not over draw 1.")
        elif rights == {MAGENTA} and lefts and all(rgb(v) == MIX_RGB
                                                   for v in lefts):
            print("        VERDICT  F5 TEST 3b PASSES.")
            print("                 left %s = the MIX: draw 2's page A green at"
                  % ", ".join(hx(v) for v in sorted(lefts)))
            print("                 alpha 0x80 composited over draw 1's page B")
            print("                 magenta, computed per channel (B=7f G=80")
            print("                 R=7f, alpha masked). The overlap is the")
            print("                 blend, not the last quad, and the page is")
            print("                 carried by the mip table -- the path b565")
            print("                 measured as live.")
        elif rights == {MAGENTA} and lefts == {GREEN}:
            print("        VERDICT  THE TABLE IS LIVE AND THE BLEND DID NOT")
            print("                 TAKE: the left half is draw 2's raw green.")
            print("                 b566 measured the RB reading its dest, so")
            print("                 this points at the FRAME, not the part.")
        elif rights == {MAGENTA} and lefts == {MAGENTA}:
            print("        VERDICT  THE TABLE IS LATCHED WITHIN AN ARM.")
            print("                 Both halves are page B. The whole texture")
            print("                 state is per-arm, and the next variable is")
            print("                 what an arm boundary does that a draw does")
            print("                 not.")
        elif lefts == {PREFILL}:
            print("        VERDICT  DRAW 2 PRODUCED NO FRAGMENTS in this rung.")
        elif rights != {MAGENTA}:
            print("        NO VERDICT  the control moved (see above).")
        else:
            print("        VERDICT  A VALUE THAT IS NOT ONE OF THE FOUR.")
            print("                 left %s. Report it as it is; do not"
                  % ", ".join(hx(v) for v in sorted(lefts)))
            print("                 round it into a branch.")

    # -----------------------------------------------------------------
    # (E) the left half read at both ends: c0 is draw 2's first column and
    # c31 its last, the two sides of its own scissor.
    # -----------------------------------------------------------------
    print()
    print("    --- (E) the left half read at both ends ---")
    dis = [a for a in live if a["c31"] != a["left"]]
    print("      c0 == c31 in %d/%d drawn frame(s)"
          % (len(live) - len(dis), len(live)))
    if dis:
        print("      !! %d frame(s) where the left half is not uniform, first"
              % len(dis))
        print("         at arm %u: c0 %s c31 %s -- the scissor edge or the box"
              % (dis[0]["arm"], hx(dis[0]["left"]), hx(dis[0]["c31"])))
        print("         geometry is not where this test assumes it is.")

if blocked:
    print()
    print("    NO OVERALL VERDICT -- these preconditions failed: %s"
          % ", ".join(blocked))
    print("    A boot that did not run the test is not a null about the part.")

print()
print("    --- (F) the boot's own health ---")
for pat, label in ((r"abort\(\) called", "abort()"),
                   (r"OP2 PANIC", "OP2 panic"),
                   (r"F4b-2b: b5\d\d REFUSED", "a refusal")):
    print("      %-12s %d" % (label, len(re.findall(pat, text))))
PY

echo
echo "=== b577 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.103 is the record ==="
