#!/bin/bash
#
# b578: F5 TEST 3b -- CARRY THE PAGE ON THE PATH THAT IS MEASURED LIVE.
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
# WHAT b578 CHANGES -- ONE THING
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
TAG="${1:-b578}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b578-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b578-preflight.strings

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
    # b578's own code. The b565 defect was a required string inherited from the
    # previous boot that the new one had replaced.
    #
    # NOT here, deliberately: "SS_DIRECT" / "SS_INDIRECT" (the transport rung
    # was deleted in b577) and "b577 REGIONS" (renamed this boot).
    local t
    for t in "b578 REGIONS arm %u pair 1" \
             "b578 OVERLAP ON at arm draw %u" \
             "b578 FS SAMPLER at arm draw %u" \
             "b578 PAIR BLEND ON at arm draw %u" \
             "mipb0 0x%08x" "IDENTITY" "DESC-MOVED" \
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

    # ABSENT -- ONLY the lines b578 renamed or removed. "b574 TEXEL A" and
    # "b574 REFUSED" are still in this build; requiring those absent would
    # reject a CORRECT image, which is the b565 defect in the other direction.
    for t in "b577 REGIONS arm %u blend %u" \
             "b577 OVERLAP ON at arm draw %u" \
             "b577 FS SAMPLER at arm draw %u" \
             "b577 BLEND ON at arm draw %u"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is not b578's code."
            bad=1
        fi
    done

    if (( bad )); then
        return 1
    fi
    echo "    preflight: b578's lines are IN (REGIONS arm/pair, OVERLAP ON,"
    echo "               FS SAMPLER, PAIR BLEND ON, mipb0, IDENTITY)"
    echo "               the b577 REGIONS/OVERLAP/SAMPLER/BLEND lines are ABSENT"
    echo "               cpus=2 + metal=2, op2_gpu=2047 with SYSMEM clear"
    return 0
}

echo "=== b578: F5 test 3b, eleventh attempt -- the page rides the mip table ==="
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

echo "=== boot: flash b578, live capture ${LIVE_SECS}s ==="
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
# The mix, computed per channel over magenta with src_alpha = 128/255:
#   R = B = 255*(127/255) = 127 = 0x7f,  G = 255*(128/255) = 128 = 0x80
# Both terms are exact (255 divides), so RGB cannot depend on RB rounding.
# Alpha is NOT exact -- 128^2/255^2 does not land on an 8-bit boundary -- so
# the comparison masks it.
MIX_RGB = 0x007f807f

def hx(v):
    return "0x%08x" % v

def rgb(v):
    return v & 0x00ffffff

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
TR = re.compile(r"b578 (FS SAMPLER|OVERLAP ON|PAIR BLEND ON) at arm draw (\d+)")
tr = {}
for l in lines:
    m = TR.search(l)
    if m:
        tr.setdefault(m.group(1), []).append(int(m.group(2)))
for k in ("FS SAMPLER", "OVERLAP ON", "PAIR BLEND ON"):
    print("      %-13s %s" % (k, ("fired at arm draw %s" % tr[k]) if k in tr
                             else "NEVER FIRED"))
blocked = []
if "OVERLAP ON" not in tr:
    print("      !! the pair never armed -- every arm is one draw and no")
    print("         composite exists. NOTHING below is a result.")
    blocked.append("no pair")
if "PAIR BLEND ON" not in tr:
    print("      !! the blend never armed -- rung 2 is missing and the")
    print("         overlap can only be read as 'last quad wins'.")
    blocked.append("no blend")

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

RE_ = re.compile(r"b578 REGIONS arm (\d+) pair 1 blend (\d) box (\d+) "
                 r"c0=(0x[0-9a-f]+) c(\d+)=(0x[0-9a-f]+) c(\d+)=(0x[0-9a-f]+) "
                 r"desc (0x[0-9a-f]+) (\S+) mipb0 (0x[0-9a-f]+) "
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
                         mipb0=int(m.group(11), 16),
                         mipb=int(m.group(12), 16)))

# The two page addresses, taken from the log's OWN declarations.
pageA = None
m = re.search(r"b561 TEX page 0x([0-9a-f]+)", text)
if m:
    pageA = int(m.group(1), 16)
pageB = None
m = re.search(r"b578 FS SAMPLER .*?page B 0x([0-9a-f]+)", text, re.S)
if m:
    pageB = int(m.group(1), 16)

print()
print("    --- (C) the descriptor pinned, and the page pair across the pair ---")
print("      %d REGIONS line(s) parsed" % len(arms))
print("      want desc 0x%08x (TEX_CONST_0 recomputed field by field," % WANT)
print("                   SWIZ_X = IDENTITY)")
print("      page A (b561 TEX page) %s   page B (b578 FS SAMPLER) %s"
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
        print("      descriptor IDENTITY on %d/%d line(s) -- pinned"
              % (len(arms), len(arms)))

    if pageA is None or pageB is None:
        print("      !! one of the two page addresses is not in the log, so")
        print("         the pair below cannot be compared. WRITER finding.")
        blocked.append("page addresses absent")
    else:
        # arm 2's odd arm is ARM 1, which runs the single-draw path (the pair
        # arms from 2), so nothing was carried into the first pair. That is the
        # boot's shape, not a page failure -- and it is named rather than
        # silently dropped, because a check that skips a value must say so.
        first = [a for a in arms if a["arm"] == 2 and a["mipb0"] == 0]
        b0 = [a for a in arms if a["mipb0"] != pageB and a not in first]
        b1 = [a for a in arms if a["mipb"] != pageA]
        print("      odd  arm slot 14 == page B on %d/%d line(s)"
              % (len(arms) - len(b0) - len(first), len(arms) - len(first)))
        print("      even arm slot 14 == page A on %d/%d line(s)"
              % (len(arms) - len(b1), len(arms)))
        if first:
            print("      (arm 2 carries 0x00000000: its odd arm is arm 1, which")
            print("       runs the single-draw path, so no value was carried.)")
        if b0 or b1:
            bad = (b0 or b1)[0]
            print("      !! first mismatch at arm %u: mipb0 %s mipb %s"
                  % (bad["arm"], hx(bad["mipb0"]), hx(bad["mipb"])))
            print("         -- the page this boot moves is not where it thinks")
            print("         it is, so no colour below can be attributed to it.")
            writer_ok = False
            blocked.append("page pair wrong")

print()
print("    --- (D) the frame, rung by rung ---")
ONE = re.compile(r"draw id 2 .*?box r0-63 c0-63 outside \d+ first (0x[0-9a-f]+)")
mk = None
for i, l in enumerate(lines):
    if re.search(r"b578 FS SAMPLER at arm draw", l):
        mk = i
        break
one = ([int(m.group(1), 16) for m in
        (ONE.search(l) for l in lines[mk:]) if m] if mk is not None else [])
control_ok = False
if one:
    dead = [v for v in one if v == BLANK]
    good = sum(1 for v in one if v == MAGENTA)
    control_ok = (good + len(dead) == len(one))
    print("      odd arms (whole box, page B): %d/%d frame(s) read %s"
          % (good, len(one) - len(dead), hx(MAGENTA)))
    if dead:
        print("      %d frame(s) read 0x00000000 (no draw landed) -- excluded"
              % len(dead))
    if not control_ok:
        other = sorted({v for v in one if v not in (MAGENTA, BLANK)})
        print("      !! %d did not: %s -- the control is not uniform, so the"
              % (len(one) - good - len(dead),
                 ", ".join(hx(v) for v in other)))
        print("         baseline this boot needs is missing.")
        blocked.append("odd-arm control moved")
else:
    print("      odd arms: no draw line -- the control was not measured")
    blocked.append("no odd-arm control")

rung0_answer = None
if not arms:
    print("      (no composite frames)")
else:
    # A frame is USABLE only if both halves carry a real colour. A blank right
    # half is an odd arm whose draw did not land; a blank left half is a lost
    # draw 2. Neither is a statement about the page, and folding them into the
    # control turns a damaged pair into "the control moved" -- which is what
    # this verdict said on its first pass over a boot that had already answered
    # the question. They are named, and the rungs are read from what is left.
    dead = [a for a in arms if a["left"] == BLANK or a["c32"] == BLANK]
    live = [a for a in arms if a not in dead]
    if dead:
        print("      damaged pairs, by arm: %s"
              % ", ".join("%d(left %s right %s)"
                          % (a["arm"], hx(a["left"]), hx(a["c32"]))
                          for a in dead))
        print("        -- one half has no colour, so neither the page nor the")
        print("           blend can be read from this pair. Excluded, and NOT")
        print("           a null about the part")

    for rung, label in ((0, "NO blend, pairs 1..30 -- the page across the boundary"),
                        (1, "BLEND, pairs 31..60 -- F5 test 3b")):
        rs = [a for a in live if a["blend"] == rung]
        print()
        print("      rung %d -- %s: %d frame(s)" % (rung, label, len(rs)))
        if not rs:
            print("        !! no frames in this rung.")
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
            print("        control  right half 0xffff00ff -- the odd arm's own")
            print("                 output, never repainted: the surface")
            print("                 persisted across the boundary")
        elif rights == {PREFILL}:
            print("        control  the right half is the SENTINEL -- the odd")
            print("                 arm did not draw, so this pair has no")
            print("                 destination and nothing to composite over")
        else:
            print("        control  MOVED: right half is %s"
                  % ", ".join(hx(v) for v in sorted(rights)))

        if not control_ok:
            print("        NO VERDICT  the odd-arm control moved (see above).")
            continue

        if rung == 0:
            # THREE COLOURS, THREE ANSWERS. This rung exists precisely so the
            # two states that look identical on the blend rung are separable.
            if not writer_ok:
                print("        NO VERDICT  the page pair or the pin failed (see")
                print("                    (C)) -- the left half cannot be")
                print("                    attributed to a page this boot wrote.")
            elif rights == {PREFILL}:
                print("        NO VERDICT  the odd arm did not draw.")
            elif lefts == {PREFILL}:
                print("        VERDICT  DRAW 2 PRODUCED NO FRAGMENTS. The")
                print("                 sentinel on the left half survived, so")
                print("                 the page was never sampled.")
                rung0_answer = "lost"
            elif lefts == {MAGENTA}:
                print("        VERDICT  THE STATE DID NOT UPDATE ACROSS THE")
                print("                 ARM BOUNDARY. Draw 2 landed (the")
                print("                 sentinel is gone) and sampled page B")
                print("                 -- the odd arm's page, not its own.")
                print("                 That contradicts b565 and must be")
                print("                 re-examined against it.")
                rung0_answer = "stale"
            elif lefts == {GREEN}:
                print("        VERDICT  THE STATE UPDATES ACROSS THE ARM")
                print("                 BOUNDARY. Draw 2 landed and sampled")
                print("                 PAGE A, which only its own mip table")
                print("                 named. b577's within-arm latch is")
                print("                 therefore an ARM boundary, not a")
                print("                 draw boundary.")
                rung0_answer = "live"
            else:
                print("        VERDICT  A VALUE THAT IS NOT ONE OF THE THREE.")
                print("                 left %s. Report it as it is; do not"
                      % ", ".join(hx(v) for v in sorted(lefts)))
                print("                 round it into a branch.")
                rung0_answer = "junk"
            continue

        if not writer_ok:
            print("        NO VERDICT  the page pair or the pin failed (see (C)).")
        elif rung0_answer == "stale":
            print("        NO VERDICT  rung 0 already showed the state does not")
            print("                    cross the boundary, so a magenta left")
            print("                    half here is the same finding, not a")
            print("                    blend finding.")
        elif rung0_answer == "lost":
            print("        NO VERDICT  rung 0 lost draw 2, so the blend had")
            print("                    nothing to composite.")
        else:
            # COUNTED, not set-compared. This rung has no sentinel -- its
            # destination is the other quad -- so a lost draw 2 leaves the odd
            # arm's magenta and CANNOT be separated from a stale state by
            # colour. Rung 0 already excluded staleness, so here a magenta
            # frame is a lost draw and is named, not averaged in.
            mix = [a for a in rs if rgb(a["left"]) == MIX_RGB]
            grn = [a for a in rs if a["left"] == GREEN]
            mag = [a for a in rs if a["left"] == MAGENTA]
            oth = [a for a in rs if a not in mix and a not in grn
                   and a not in mag]
            print("        counted: %d mix, %d raw green, %d magenta, %d other"
                  % (len(mix), len(grn), len(mag), len(oth)))
            if mag:
                print("        magenta frames (draw 2 did not land): %s"
                      % ", ".join(str(a["arm"]) for a in mag))
            if oth:
                print("        other values: %s"
                      % ", ".join("%d %s" % (a["arm"], hx(a["left"]))
                                  for a in oth))

            if mix and not grn and not oth:
                print("        VERDICT  F5 TEST 3b PASSES.")
                print("                 left %s = the MIX: page A's green at"
                      % hx(mix[0]["left"]))
                print("                 alpha 0x80 composited over the odd")
                print("                 arm's page B magenta, computed per")
                print("                 channel (B=7f G=80 R=7f, alpha masked).")
                print("                 %d/%d frame(s)." % (len(mix), len(rs)))
                print("                 Two quads, one offset, and the overlap")
                print("                 is the blend -- not the last quad --")
                print("                 with the composite carried across an")
                print("                 ARM boundary, because the texture state")
                print("                 is captured once per arm (b577).")
            elif grn and not mix:
                print("        VERDICT  THE PAGE MOVED AND THE BLEND DID NOT")
                print("                 TAKE: the left half is draw 2's raw")
                print("                 green. b566 measured the RB reading its")
                print("                 dest, so this points at the FRAME.")
            elif not mix:
                print("        VERDICT  NO FRAME CARRIES THE MIX. Report the")
                print("                 counts above as they are; do not round")
                print("                 them into a branch.")
            else:
                print("        VERDICT  MIXED: %d frame(s) are the blend and"
                      % len(mix))
                print("                 %d are not. The majority answer stands"
                      % (len(rs) - len(mix)))
                print("                 and the exceptions are named above.")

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
echo "=== b578 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.105 is the record ==="
