#!/bin/bash
#
# b575: F5 TEST 3b, NINTH ATTEMPT -- DOES *ANY* DESCRIPTOR FIELD REACH DRAW 2?
#
# WHERE b574 LEFT IT
#
#   b573 gave each page a table slot and selected with TEX_CONST_2.INDX; both
#   draws still read slot 14. b574 re-armed the CACHE|CACHEINVALID bind before
#   draw 2 so the SP would re-fetch; the bind fired 61 times (once for the flip,
#   once per arm), retired 4/4 every time, and every frame stayed 0xffff00ff.
#   b574's per-draw line settles the last alternative reading of b573:
#
#     draw id 2 ... changed 2048/4096 box r0-63 c0-31 outside 0 first 0xffff00ff
#
#   2048 dwords is the left half, c0-31 is the left half, and `first` is dword
#   0 of the box -- so draw 2 DID produce fragments on the left half and the
#   colour it produced is page B's. Not "draw 1 painted everything".
#
# TWO SHAPES LEFT, AND b575 SEPARATES THEM WITH ONE FIELD
#
#   H1  the SB_FRAG_TEX / ST_CONSTANTS load is ONE-SHOT: the second draw's
#       descriptor is accepted and ignored, and no field of it can ever differ
#       between two draws.
#   H2  INDX specifically is not the selector: the descriptor DOES reach draw 2
#       and b573 moved a field that is not the one that picks the mip slot.
#
#   The probe is TEX_CONST_0.SWIZ_X = A3XX_TEX_ZERO (4). It is in the same four
#   dwords as INDX, it changes the sampled COLOUR, and it touches neither the
#   mip table, the BASETABLEPTR nor the page.
#
# THE FRAME (arms 61..120, two draws each; arms 1..60 are one draw)
#
#   draw 1  x >= 32   page B, INDX 14, SWIZ identity   -> right half
#   draw 2  x <  32   page B, INDX 14, SWIZ_X = ZERO   -> left half
#
#   Both draws sample the SAME texel, so the mip table is not a variable at
#   all. The right half is the control and must stay 0xffff00ff.
#
# THE PREDICTION, COMPUTED FROM THE BYTE ORDER THIS PROJECT MEASURED
#
#   page B's texel is 0xffff00ff: byte 0 = ff (B), byte 1 = 00 (G),
#   byte 2 = ff (R), byte 3 = ff (A). (`0xffff0000` is RED because byte 2 is.)
#   Zeroing the first output channel removes one of the two ff bytes:
#
#     left 0xffff0000   SWIZ_X names byte 0 (B)  -> the descriptor reaches
#     left 0xff0000ff   SWIZ_X names byte 2 (R)     draw 2; INDX is simply
#                                                   not the selector
#     left 0xffff00ff   neither byte moved       -> H1: the descriptor load is
#                                                   one-shot
#     left 0xa5a5a5a5   draw 2 produced nothing  -> the pre-fill survived
#
#   Both positive rows are ONE conclusion, so the verdict accepts the SET and
#   prints what it got. A four-value prediction is a set of allowed values, not
#   four at once.
#
TAG="${1:-b575}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b575-b1.img"

FB="./tools/platform-tools/fastboot"
[[ -x "$FB" ]] || FB="fastboot"

fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

# b543: `[ -n "$out" ]` called host noise a device -- attempts 2-8 said
# "device present" after the phone had left the bus. Require the mode word the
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
    local img="$1" bad=0 dump=/tmp/b575-preflight.strings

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
    # image, so this list is the diff against what b575's own code emits.
    #
    # NOTE what is NOT here: "b574 BLEND ON". A306_BLEND_ARM is 200 this boot,
    # so that block never runs; requiring it would be a claim about code the
    # build may have folded away.
    local t
    for t in "b575 FS SAMPLER at arm draw %u" \
             "b575 OVERLAP ON at arm draw %u (after %u)" \
             "b575 REGIONS box %u c0=0x%08x" \
             "desc 0x%08x %s" \
             "SWIZ-PAGE" "STALE-PAGE" \
             "b558 FLIP BIND at arm draw %u" \
             "b561 TEX page 0x%08x" \
             "b553 INITIAL PROG %u" \
             "b552 DEFERRED BIND after %u unnamed" \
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

    # ABSENT -- b574's own tags. If any is present this is b574's kernel, whose
    # REGIONS line carries `scissor` and `mipindx` and whose draw 2 samples page
    # A -- three things b575 does not have.
    #
    # ONLY the three lines b575 RENAMED are here. "b574 TEXEL A", "b574
    # REFUSED" and "b574 BLEND ON" are still in this build and must not be
    # listed: requiring an ABSENT string that the build legitimately prints
    # rejects a CORRECT image, which is the b565 defect in the other direction.
    for t in "b574 REGIONS box %u r0 c0=0x%08x" \
             "b574 FS SAMPLER at arm draw %u" \
             "b574 OVERLAP ON at arm draw %u (after %u)" \
             "mipindx %u/%u" \
             "b573 REGIONS box %u r0 c0=0x%08x" \
             "b572 REGIONS box %u r0 c0=0x%08x" \
             "b571 REGIONS box %u r0 c0=0x%08x" \
             "b570 REGIONS box %u r0 c0=0x%08x"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img STILL CONTAINS \"$t\" -- this is the OLD kernel."
            echo "   Do NOT flash it."
            bad=1
        fi
    done

    # A PROGRAM IS NOT A STRING. Two byte checks: the sampler program this boot
    # runs from arm 1, and kIr3MovHalf which is still in kOp2FsProgs and must
    # therefore still be emitted.
    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); sam=struct.pack("<10I",0x00000000,0x20244004,0x00000001,0x20244005,0x00000009,0xa0c01f00,0x00000000,0x03000000,0x00000000,0x00000000); half=struct.pack("<10I",0x3f000000,0x20444000,0x3f000000,0x20444001,0x3f000000,0x20444002,0x3f000000,0x20444003,0x00000000,0x03000000); sys.exit(0 if (sam in d and half in d) else 1)' "$img"; then
        echo "!! $img does not carry kIr3SamTex and kIr3MovHalf as byte arrays."
        echo "   The build did not take. Do NOT flash it."
        bad=1
    fi
    return $bad
}

echo "=== b575: F5 test 3b, ninth attempt -- does any descriptor field reach draw 2? ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: b575's lines are IN (including desc and SWIZ-PAGE)"
echo "               b574/b573/b572/b571/b570 tags are ABSENT (proved, not assumed)"
echo "               kIr3SamTex + kIr3MovHalf are IN as bytes, cpus=2 + metal=2,"
echo "               op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
# b575 CHANGES THE KERNEL ONLY: one dword of the descriptor, one global, and
# the removal of a flag. No page, no program, no bind.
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

echo "=== boot: flash b575, live capture ${LIVE_SECS}s ==="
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

MAGENTA  = 0xffff00ff
GREEN    = 0x8000ff00
PREFILL  = 0xa5a5a5a5
BLANK    = 0x00000000
# The two halves of the probe prediction. Both are ONE conclusion: the
# descriptor reached draw 2 and only the channel the swizzle names moved.
PROBE = {0xffff0000: "SWIZ_X names byte 0 (B) -- the B channel was zeroed",
         0xff0000ff: "SWIZ_X names byte 2 (R) -- the R channel was zeroed"}

def hx(v):
    return "0x%08x" % v

print()
print("    --- (A) the transitions, as fired ---")
TR = re.compile(r"b575 (FS SAMPLER|OVERLAP ON) at arm draw (\d+)")
tr = {}
for l in lines:
    m = TR.search(l)
    if m:
        tr.setdefault(m.group(1), []).append(int(m.group(2)))
for k in ("FS SAMPLER", "OVERLAP ON"):
    print("      %-11s %s" % (k, ("fired at arm draw %s" % tr[k]) if k in tr
                             else "NEVER FIRED"))
if "OVERLAP ON" not in tr:
    print("      !! the overlap never armed -- every frame is one draw and the")
    print("         probe was never run. NOTHING below can be read as a result.")

# ---------------------------------------------------------------------------
# (B) THE REMOVED MECHANISM, PROVED REMOVED.
#
# b574's re-arm is gone, so the flip bind must fire ONCE (the flip) and not
# once per arm. This is the count that makes the removal a measurement rather
# than a claim about the source: b574 read 61 here.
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
    print("      !! the flip's own bind did not fire either -- the program the")
    print("         arms execute is not the one this boot meant to bind")
else:
    print("      !! MORE THAN ONE: b574's re-arm is still in this build")

# ---------------------------------------------------------------------------
# (C) THE DESCRIPTOR PAGE. A measurement of the writer is not one of the
# reader, so the line carries both: `desc` is read back out of the constant
# page after draw 2's drawPrepare, `want` is what it was asked to write. If the
# page does not hold the probe value, the probe was never in a position to be
# tested and a null would be about the writer.
# ---------------------------------------------------------------------------
RE_ = re.compile(r"b575 REGIONS box (\d+) c0=(0x[0-9a-f]+) c(\d+)=(0x[0-9a-f]+) "
                 r"c(\d+)=(0x[0-9a-f]+) desc (0x[0-9a-f]+) (\S+) "
                 r"mip0 (0x[0-9a-f]+) mipb (0x[0-9a-f]+) indx (\d+)")
arms = []
for l in lines:
    m = RE_.search(l)
    if m:
        arms.append(dict(box=int(m.group(1)),
                         left=int(m.group(2), 16),
                         c31=int(m.group(4), 16),
                         c32=int(m.group(6), 16),
                         desc=int(m.group(7), 16),
                         tag=m.group(8),
                         mip0=int(m.group(9), 16),
                         mipb=int(m.group(10), 16),
                         indx=int(m.group(11))))

# THE EXPECTED DESCRIPTOR, COMPUTED FIELD BY FIELD FROM a3xx.xml.
#
# A predicted register word must be computed, not typed: b566 predicted
# MRT0.BLEND_CONTROL by hand, dropped one field, and the kernel was right.
# The fields below are a3xx.xml's own A3XX_TEX_CONST_0, and the swizzle value
# is the enum's A3XX_TEX_ZERO.
TILE_MODE_LINEAR = 0
SRGB_OFF         = 0
SWIZ_X_ZERO      = 4          # A3XX_TEX_ZERO
SWIZ_Y, SWIZ_Z, SWIZ_W = 1, 2, 3
MIPLVLS_ONE      = 0
MSAATEX_1X       = 0
TFMT_8_8_8_8     = 0x33
NOCONVERT_OFF    = 0
TEX_2D           = 1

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

WANT = texconst0(SWIZ_X_ZERO)

print()
print("    --- (C) the descriptor page, writer and reader compared ---")
print("      %d REGIONS line(s) parsed" % len(arms))
print("      want 0x%08x (TEX_CONST_0 recomputed field by field, SWIZ_X=ZERO)"
      % WANT)
if not arms:
    print("      !! none. The verdict has nothing to read; check the capture")
    print("         length and that the arm loop ran (see (A)).")
else:
    ok = [a for a in arms if a["desc"] == WANT and a["tag"] == "SWIZ-PAGE"]
    distinct = {a["desc"] for a in arms}
    print("      desc read back: %s"
          % (hx(next(iter(distinct))) if len(distinct) == 1
             else ", ".join(hx(v) for v in sorted(distinct))))
    print("      desc == want AND flagged SWIZ-PAGE on %d/%d line(s)"
          % (len(ok), len(arms)))
    if len(ok) != len(arms):
        bad = [a for a in arms if a["desc"] != WANT or a["tag"] != "SWIZ-PAGE"][0]
        print("      !! first mismatch: desc %s, flag %s -- the constant page"
              % (hx(bad["desc"]), bad["tag"]))
        print("         does not hold the probe, so no colour below can be")
        print("         attributed to SWIZ. That is a WRITER finding, not a")
        print("         reader one, and it is not a null about the GPU.")
    print("      mip0 %s  mipb %s  indx %d  (the page and the slot are NOT"
          % (hx(arms[0]["mip0"]), hx(arms[0]["mipb"]), arms[0]["indx"]))
    print("      variables this boot: both draws read page B at that slot)")

# ---------------------------------------------------------------------------
# (D) THE FRAME.
# ---------------------------------------------------------------------------
print()
print("    --- (D) the two halves of each frame ---")
if not arms:
    print("      (no frames)")
else:
    groups = {}
    for a in arms:
        groups.setdefault((a["left"], a["c32"]), []).append(a)

    for (lv, rv), g in sorted(groups.items(), key=lambda kv: -len(kv[1])):
        print("      left %s  right %s   x%d%s" % (hx(lv), hx(rv), len(g),
              "  (blank arms)" if (lv == BLANK and rv == BLANK) else ""))

    # BLANK FRAMES ARE NOT A COLOUR. An arm where neither draw landed reads
    # 0x00000000 on both halves, and folding that into the control set makes a
    # verdict refuse a boot whose 56 drawn frames all agree. b575's REGIONS
    # line carries no arm number, so these can only be COUNTED here -- which is
    # exactly why b576 puts `arm` on the line.
    blanks = [a for a in arms if a["left"] == BLANK and a["c32"] == BLANK]
    live   = [a for a in arms if a not in blanks]
    if blanks:
        print("      blank frames (both halves 0x00000000): %d -- neither draw"
              % len(blanks))
        print("        landed in them; excluded below and NOT a null about the")
        print("        probe. This line cannot name them: it has no arm field.")

    lefts  = {a["left"] for a in live}
    rights = {a["c32"] for a in live}

    print()
    # The control first: draw 1 is untouched by this boot, so if the right
    # half is not page B's magenta the frame is not the one being described.
    if rights == {MAGENTA}:
        print("      CONTROL  right half 0xffff00ff in every frame -- draw 1 is")
        print("               page B, INDX 14, identity swizzle, as designed")
    else:
        print("      CONTROL FAILED  the right half is %s, not 0xffff00ff:"
              % ", ".join(hx(v) for v in sorted(rights)))
        print("               draw 1's own state moved, so the left half cannot")
        print("               be attributed to the descriptor probe either.")

    print()
    # A PRECONDITION THAT FAILED IS NOT A NULL. If the probe never reached the
    # page, or the control moved, no colour below is about the swizzle, and
    # printing a verdict anyway is how a boot that tested nothing gets quoted
    # as a result.
    blocked = None
    if len(ok) != len(arms):
        blocked = ("the constant page does not hold the probe (see (C)) -- "
                   "the swizzle was never in a position to be sampled")
    elif rights != {MAGENTA}:
        blocked = ("the right half is not 0xffff00ff (see (D) CONTROL) -- "
                   "draw 1's own state moved, so the left half has no control")
    if blocked:
        print("      NO VERDICT  %s." % blocked)
        print("                  Fix the precondition and re-run; do not read")
        print("                  the left half as a statement about the GPU.")
    elif lefts == {MAGENTA}:
        if rights == {MAGENTA}:
            print("      VERDICT  H1 -- THE DESCRIPTOR LOAD IS ONE-SHOT.")
            print("               Draw 2's SB_FRAG_TEX/ST_CONSTANTS load carries")
            print("               SWIZ_X = ZERO (proved in (C)) and the fetch")
            print("               still produced the unswizzled texel. No field")
            print("               of that block can differ between two draws.")
            print("               NEXT: the transport. fd3 emits this block with")
            print("               SS_DIRECT and this port substitutes SS_INDIRECT")
            print("               -- the one difference from the reference.")
        else:
            print("      VERDICT  INCOHERENT -- left is magenta but the control")
            print("               moved. Re-read the capture.")
    elif lefts & set(PROBE):
        for v in sorted(lefts & set(PROBE)):
            print("      VERDICT  H2 -- THE DESCRIPTOR REACHES DRAW 2.")
            print("               left %s: %s" % (hx(v), PROBE[v]))
        if lefts - set(PROBE):
            print("               (also seen: %s -- not one of the two channels,"
                  % ", ".join(hx(v) for v in sorted(lefts - set(PROBE))))
            print("                so read the group table above before quoting)")
        print("               So b573's null is about the FIELD, not the")
        print("               transport: INDX is not what selects the mip slot.")
        print("               NEXT: find the field that is. Candidates, in the")
        print("               reference's own order: the sampler block (loaded")
        print("               with ST_SHADER at the same DST 16), and")
        print("               TPL1_TP_FS_TEX_OFFSET.BASETABLEPTR, which b571/")
        print("               b572 measured as moving the read.")
    elif lefts == {PREFILL}:
        print("      VERDICT  DRAW 2 PRODUCED NO FRAGMENTS.")
        print("               The left half still holds the pre-fill, so the")
        print("               swizzle was never sampled. Not a descriptor")
        print("               finding -- check draw 2's scissor and fences.")
    else:
        print("      VERDICT  A VALUE THAT IS NOT ONE OF THE FOUR.")
        print("               left %s. Report it as it is; do not round it into"
              % ", ".join(hx(v) for v in sorted(lefts)))
        print("               a branch. 0xffff0000 is RED, 0xff0000ff is BLUE-")
        print("               WITH-RED-ZERO, 0xffff00ff is MAGENTA, 0xa5a5a5a5")
        print("               is the pre-fill.")

    # -----------------------------------------------------------------
    # (E) THE LEFT HALF READ AT BOTH ENDS. c0 is draw 2's first column and
    # c31 its last -- the two sides of its own scissor. If they disagree the
    # box geometry is not where this test assumes it is, and a single probe
    # at c0 would describe a half it has not looked at.
    # -----------------------------------------------------------------
    print()
    print("    --- (E) the left half read at both ends ---")
    dis = [a for a in live if a["c31"] != a["left"]]
    print("      c0 == c31 in %d/%d drawn frame(s)"
          % (len(live) - len(dis), len(live)))
    if dis:
        a = dis[0]
        print("      !! %d frame(s) where the left half is not uniform:" % len(dis))
        print("         c0 %s c31 %s -- the scissor edge or the box geometry"
              % (hx(a["left"]), hx(a["c31"])))
        print("         is not where this test assumes it is.")

print()
print("    --- (F) the boot's own health ---")
for pat, label in ((r"abort\(\) called", "abort()"),
                   (r"OP2 PANIC", "OP2 panic"),
                   (r"F4b-2b: b5\d\d REFUSED", "a refusal")):
    n = len(re.findall(pat, text))
    print("      %-12s %d" % (label, n))
PY

echo
echo "=== b575 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.99 is the record ==="
