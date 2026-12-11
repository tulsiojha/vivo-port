#!/bin/bash
#
# b576: F5 TEST 3b, TENTH ATTEMPT -- THE TRANSPORT, AS A RUNG.
#
# WHERE b575 LEFT IT
#
#   b575 put TEX_CONST_0.SWIZ_X = A3XX_TEX_ZERO on draw 2 only, kept both draws
#   on page B at INDX 14, and clipped draw 1 to x >= 32. The constant page was
#   proved to hold the probe (desc 0x4cc068c0, SWIZ-PAGE, 60/60) and the left
#   half still read 0xffff00ff in all 56 frames that drew. So NO FIELD of
#   SB_FRAG_TEX / ST_CONSTANTS reaches a second draw: b573 moved INDX, b574
#   re-bound the program, b575 moved the channel swizzle, and the second draw's
#   fetch is the first draw's state every time.
#
# WHAT b576 CHANGES -- ONE THING
#
#   The transport of the sampler and descriptor loads. fd3_emit.c:171-228 emits
#   this exact block with SS_DIRECT (the dwords ride in the ring) and it works
#   on this silicon; this driver substitutes SS_INDIRECT for all three texture
#   loads on b420's measurement that SS_DIRECT does not deliver in the
#   submission that draws. b420 measured that for the FS CONSTANTS block.
#   Nobody has measured it for SB_FRAG_TEX.
#
# THE RUNGS
#
#   arms  1..60    one draw, page B over the box           whole box 0xffff00ff
#   arms 61..90    two draws, probe on draw 2, INDIRECT    left 0xffff00ff
#                  ^ the control: b575's own null, reproduced inside this boot
#   arms 91..120   two draws, probe on draw 2, SS_DIRECT   left one of four
#
#   The mip table stays SS_INDIRECT in both rungs: its content is invariant
#   across draws, so moving it too would make a null unreadable.
#
# THE FOUR ANSWERS OF THE DIRECT RUNG
#
#   right 0xffff00ff, left 0xffff0000 / 0xff0000ff
#       SS_DIRECT DELIVERS PER DRAW. The freeze was the transport, and F5's
#       mechanism is complete: the descriptor is what carries the page.
#   right 0xffff00ff, left 0xffff00ff
#       SS_DIRECT delivers and is still one-shot, so the latch is downstream of
#       the CP's own load -- the state store itself. Next: the 0x2342 write,
#       which this port issues on every draw and fd3 issues once.
#   right NOT 0xffff00ff, left 0xffff00ff
#       SS_DIRECT is ONE DRAW LATE: draw 1 of arm N used arm N-1's draw-2
#       descriptor, which is the swizzled one. Readable only because the probe
#       is on draw 2 -- a one-draw-late transport is invisible to a test whose
#       two draws differ in a field that is the same in both.
#   junk on both halves
#       SS_DIRECT does not deliver this block at all on this part.
#
TAG="${1:-b576}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b576-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b576-preflight.strings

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

    # REQUIRED -- every string below is one THIS build prints. The b565 defect
    # was a required string inherited from the previous boot that the new one
    # had replaced, so this list is the diff against b576's own code.
    #
    # NOT here, deliberately: "b576 BLEND ON" -- A306_BLEND_ARM is 200 this
    # boot, so that block never runs.
    local t
    for t in "b576 REGIONS arm %u tr %u box %u" \
             "b576 TRANSPORT %s at arm draw %u" \
             "b576 OVERLAP ON at arm draw %u (after %u)" \
             "b576 FS SAMPLER at arm draw %u" \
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

    # ABSENT -- ONLY the lines b576 renamed. "b575 TEXEL A", "b575 REFUSED" and
    # "b575 BLEND ON" are still in this build; requiring those absent would
    # reject a CORRECT image, which is the b565 defect in the other direction.
    for t in "b575 REGIONS arm %u tr %u box %u" \
             "b575 OVERLAP ON at arm draw %u (after %u)" \
             "b575 FS SAMPLER at arm draw %u" \
             "b574 REGIONS box %u c0=0x%08x" \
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

    if ! python3 -c 'import sys,struct; d=open(sys.argv[1],"rb").read(); sam=struct.pack("<10I",0x00000000,0x20244004,0x00000001,0x20244005,0x00000009,0xa0c01f00,0x00000000,0x03000000,0x00000000,0x00000000); half=struct.pack("<10I",0x3f000000,0x20444000,0x3f000000,0x20444001,0x3f000000,0x20444002,0x3f000000,0x20444003,0x00000000,0x03000000); sys.exit(0 if (sam in d and half in d) else 1)' "$img"; then
        echo "!! $img does not carry kIr3SamTex and kIr3MovHalf as byte arrays."
        echo "   The build did not take. Do NOT flash it."
        bad=1
    fi
    return $bad
}

echo "=== b576: F5 test 3b, tenth attempt -- the transport, as a rung ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: b576's lines are IN (REGIONS arm/tr, TRANSPORT, SWIZ-PAGE)"
echo "               the b575/b574/b573/b572/b571/b570 REGIONS lines are ABSENT"
echo "               kIr3SamTex + kIr3MovHalf are IN as bytes, cpus=2 + metal=2,"
echo "               op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
# b576 CHANGES THE KERNEL ONLY: the transport of two packets, one global, one
# rung. No page, no program, no bind.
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

echo "=== boot: flash b576, live capture ${LIVE_SECS}s ==="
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
PREFILL  = 0xa5a5a5a5
BLANK    = 0x00000000
PROBE = {0xffff0000: "SWIZ_X names byte 0 (B) -- the B channel was zeroed",
         0xff0000ff: "SWIZ_X names byte 2 (R) -- the R channel was zeroed"}

def hx(v):
    return "0x%08x" % v

# THE EXPECTED DESCRIPTOR, COMPUTED FIELD BY FIELD FROM a3xx.xml. A predicted
# register word must be computed, not typed: b566 predicted MRT0.BLEND_CONTROL
# by hand, dropped one field, and the kernel was right.
TILE_MODE_LINEAR, SRGB_OFF = 0, 0
SWIZ_X_ZERO = 4                     # A3XX_TEX_ZERO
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

WANT = texconst0(SWIZ_X_ZERO)

print()
print("    --- (A) the transitions, as fired ---")
TR = re.compile(r"b576 (FS SAMPLER|OVERLAP ON) at arm draw (\d+)")
tr = {}
for l in lines:
    m = TR.search(l)
    if m:
        tr.setdefault(m.group(1), []).append(int(m.group(2)))
for k in ("FS SAMPLER", "OVERLAP ON"):
    print("      %-11s %s" % (k, ("fired at arm draw %s" % tr[k]) if k in tr
                             else "NEVER FIRED"))
TP = re.compile(r"b576 TRANSPORT (SS_\w+) at arm draw (\d+) \(after (\d+)\)")
tp = TP.findall(text)
print("      TRANSPORT  %s" % (" -> ".join("%s at arm draw %s" % (a, b)
                                           for a, b, _ in tp) if tp
                               else "NEVER FIRED"))
if "OVERLAP ON" not in tr:
    print("      !! the overlap never armed -- every frame is one draw and the")
    print("         probe was never run. NOTHING below is a result.")
if not tp:
    print("      !! the transport never switched: both rungs used the same")
    print("         transport and this boot cannot separate them.")

# ---------------------------------------------------------------------------
# (B) b574's re-arm, proved removed: the flip bind must fire ONCE.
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
else:
    print("      !! MORE THAN ONE: b574's re-arm is still in this build")

# ---------------------------------------------------------------------------
# (C) the descriptor page: writer and reader compared.
# ---------------------------------------------------------------------------
RE_ = re.compile(r"b576 REGIONS arm (\d+) tr (\d) box (\d+) c0=(0x[0-9a-f]+) "
                 r"c(\d+)=(0x[0-9a-f]+) c(\d+)=(0x[0-9a-f]+) "
                 r"desc (0x[0-9a-f]+) (\S+) mip0 (0x[0-9a-f]+) "
                 r"mipb (0x[0-9a-f]+) indx (\d+)")
arms = []
for l in lines:
    m = RE_.search(l)
    if m:
        arms.append(dict(arm=int(m.group(1)), tr=int(m.group(2)),
                         left=int(m.group(4), 16),
                         c31=int(m.group(6), 16),
                         c32=int(m.group(8), 16),
                         desc=int(m.group(9), 16), tag=m.group(10),
                         mip0=int(m.group(11), 16),
                         mipb=int(m.group(12), 16),
                         indx=int(m.group(13))))

print()
print("    --- (C) the descriptor page, writer and reader compared ---")
print("      %d REGIONS line(s) parsed" % len(arms))
print("      want 0x%08x (TEX_CONST_0 recomputed field by field, SWIZ_X=ZERO)"
      % WANT)
writer_ok = bool(arms)
if not arms:
    print("      !! none. The verdict has nothing to read.")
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
        print("      !! first mismatch at arm %u: desc %s, flag %s -- the"
              % (bad["arm"], hx(bad["desc"]), bad["tag"]))
        print("         constant page does not hold the probe, so no colour")
        print("         below can be attributed to SWIZ. WRITER finding.")
        writer_ok = False
    print("      mip0 %s  mipb %s  indx %d  (the page and the slot are NOT"
          % (hx(arms[0]["mip0"]), hx(arms[0]["mipb"]), arms[0]["indx"]))
    print("      variables: both draws read page B at that slot, both rungs)")

# ---------------------------------------------------------------------------
# (D) THE FRAME, PER RUNG.
# ---------------------------------------------------------------------------
print()
print("    --- (D) the frame, rung by rung ---")
if not arms:
    print("      (no frames)")
else:
    blanks = [a for a in arms if a["left"] == BLANK and a["c32"] == BLANK]
    live   = [a for a in arms if a not in blanks]
    if blanks:
        print("      blank frames (both halves 0x00000000), by arm: %s"
              % ", ".join(str(a["arm"]) for a in blanks))
        print("        -- neither draw landed in these arms; excluded from the")
        print("           rungs and NOT a null about the probe")

    for rung, label in ((0, "SS_INDIRECT -- the control, arms <= 90"),
                        (1, "SS_DIRECT -- arms > 90")):
        rs = [a for a in live if a["tr"] == rung]
        print()
        print("      rung %d -- %s: %d frame(s)" % (rung, label, len(rs)))
        if not rs:
            print("        !! no frames in this rung: the two transports were")
            print("           not both measured and nothing can be compared.")
            continue
        groups = {}
        for a in rs:
            groups.setdefault((a["left"], a["c32"]), []).append(a)
        for (lv, rv), g in sorted(groups.items(), key=lambda kv: -len(kv[1])):
            print("        left %s  right %s   x%d  arms %s%s"
                  % (hx(lv), hx(rv), len(g),
                     ",".join(str(x["arm"]) for x in g[:4]),
                     " ..." if len(g) > 4 else ""))
        lefts  = {a["left"] for a in rs}
        rights = {a["c32"] for a in rs}
        print()
        if rights == {MAGENTA}:
            print("        control  right half 0xffff00ff -- draw 1 is page B,")
            print("                 INDX 14, identity swizzle")
        else:
            print("        control  MOVED: right half is %s"
                  % ", ".join(hx(v) for v in sorted(rights)))

        if rung == 0:
            if lefts == {MAGENTA} and rights == {MAGENTA}:
                print("        RUNG 0 OK  reproduces b575's null: an indirect")
                print("                   descriptor load is one-shot")
            else:
                print("        RUNG 0 NOT A CONTROL  the indirect rung did not")
                print("                   reproduce b575, so rung 1 has no")
                print("                   baseline in this boot")
            continue

        if not writer_ok:
            print("        NO VERDICT  the constant page does not hold the")
            print("                    probe (see (C)) -- SWIZ was never in a")
            print("                    position to be sampled")
        elif rights != {MAGENTA} and lefts == {MAGENTA}:
            print("        VERDICT  SS_DIRECT IS ONE DRAW LATE.")
            print("                 Draw 1 used the PREVIOUS draw-2 descriptor,")
            print("                 which is the swizzled one, so the control")
            print("                 moved while draw 2 got draw 1's identity")
            print("                 descriptor. The transport lands, but after")
            print("                 the draw that named it.")
        elif rights == {MAGENTA} and lefts & set(PROBE):
            print("        VERDICT  SS_DIRECT DELIVERS PER DRAW.")
            for v in sorted(lefts & set(PROBE)):
                print("                 left %s: %s" % (hx(v), PROBE[v]))
            print("                 The freeze was the TRANSPORT, not the store:")
            print("                 an indirect load of SB_FRAG_TEX lands once,")
            print("                 and the same block carried in the ring lands")
            print("                 on every draw. F5's mechanism is complete --")
            print("                 the descriptor is what carries the page")
            print("                 between two draws.")
        elif rights == {MAGENTA} and lefts == {MAGENTA}:
            print("        VERDICT  SS_DIRECT DELIVERS AND IS STILL ONE-SHOT.")
            print("                 So the latch is downstream of the CP's own")
            print("                 load -- the state store itself. Next: the")
            print("                 TPL1_TP_FS_TEX_OFFSET (0x2342) write, which")
            print("                 this port issues on every draw and fd3")
            print("                 issues once.")
        elif lefts == {PREFILL}:
            print("        VERDICT  DRAW 2 PRODUCED NO FRAGMENTS in this rung.")
            print("                 The pre-fill survived, so the swizzle was")
            print("                 never sampled -- not a transport finding.")
        else:
            print("        VERDICT  A VALUE THAT IS NOT ONE OF THE FOUR.")
            print("                 left %s. Report it as it is; do not"
                  % ", ".join(hx(v) for v in sorted(lefts)))
            print("                 round it into a branch. Junk on both halves")
            print("                 means SS_DIRECT does not deliver this block")
            print("                 at all on this part.")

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

print()
print("    --- (F) the boot's own health ---")
for pat, label in ((r"abort\(\) called", "abort()"),
                   (r"OP2 PANIC", "OP2 panic"),
                   (r"F4b-2b: b5\d\d REFUSED", "a refusal")):
    print("      %-12s %d" % (label, len(re.findall(pat, text))))
PY

echo
echo "=== b576 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.101 is the record ==="
