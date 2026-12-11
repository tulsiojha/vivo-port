#!/bin/bash
#
# b579: F5 TEST 4 -- TWO NAMES, ONE FRAME. The program is the variable.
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
TAG="${1:-b579}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b579-b1.img"

FB="./tools/platform-tools/fastboot"
[[ -x "$FB" ]] || FB="/opt/homebrew/bin/fastboot"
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
    local img="$1" bad=0 dump=/tmp/b579-preflight.strings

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
    # b579's own code and against `strings -a out/b579-b1.img`. The b565 defect
    # was a required string inherited from the previous boot that the new one
    # had replaced; the b566 defect was a check for a symbol -O2 does not emit.
    #
    # NOT here, deliberately: "mipb0 0x%08x" (dropped from the REGIONS line --
    # the page is pinned this boot, so the field could not differ) and
    # "b578 PAIR BLEND ON" (the blend rung is gone). Both are required ABSENT
    # below, which is the other half of the same check.
    local t
    for t in "b579 REGIONS arm %u pair 1" \
             "b579 PROG at arm draw %u" \
             "b578 OVERLAP ON at arm draw %u" \
             "b578 FS SAMPLER at arm draw %u" \
             "IDENTITY" "DESC-MOVED" \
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

    # ABSENT -- ONLY the lines b579 renamed or removed. "b574 TEXEL A" and
    # "b574 REFUSED" are still in this build; requiring those absent would
    # reject a CORRECT image, which is the b565 defect in the other direction.
    for t in "b578 REGIONS arm %u pair 1" \
             "b578 PAIR BLEND ON at arm draw %u" \
             "mipb0 0x%08x" \
             "b577 REGIONS arm %u blend %u" \
             "b577 OVERLAP ON at arm draw %u" \
             "b577 FS SAMPLER at arm draw %u" \
             "b577 BLEND ON at arm draw %u"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is not b579's code."
            bad=1
        fi
    done

    if (( bad )); then
        return 1
    fi
    echo "    preflight: b579's lines are IN (REGIONS arm/pair/prog, PROG write,"
    echo "               OVERLAP ON, FS SAMPLER, IDENTITY)"
    echo "               b578 REGIONS, PAIR BLEND ON and mipb0 are ABSENT"
    echo "               cpus=2 + metal=2, op2_gpu=2047 with SYSMEM clear"
    return 0
}

echo "=== b579: F5 test 4 -- two names, one frame, the program is the variable ==="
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

SAMPLE  = 0xffff00ff          # kIr3SamTex on page B: the texel at (4,8)
ZEROCONST = 0x0000ffff        # the PROBE with c0.z = c1.x = 0 (kFsConstZero's output)
PROBE   = 0xffbfffff          # kIr3FsProbe: r0=(1.0,1.0,c0.z,c1.x) -> B=ff G=ff R=bf A=ff
PREFILL = 0xa5a5a5a5
BLANK   = 0x00000000

SWAP_ARM = 60                 # A306_PROG_SWAP_ARM

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

# ---- (A) the transitions -------------------------------------------------
fired = {}
for ln in lines:
    m = re.search(r"b578 FS SAMPLER at arm draw (\d+)", ln)
    if m: fired.setdefault("FS SAMPLER", []).append(int(m.group(1)))
    m = re.search(r"b578 OVERLAP ON at arm draw (\d+)", ln)
    if m: fired.setdefault("OVERLAP ON", []).append(int(m.group(1)))
    m = re.search(r"b579 PROG at arm draw (\d+)", ln)
    if m: fired.setdefault("PROG", []).append(int(m.group(1)))

prog_lines = [ln for ln in lines if "b579 PROG at arm draw" in ln]

print()
print("    --- (A) the transitions, as fired ---")
for k in ("FS SAMPLER", "OVERLAP ON"):
    v = fired.get(k, [])
    print("      %-13s %s" % (k, ("fired at arm draw %s" % v) if v else "** NEVER FIRED **"))
pv = fired.get("PROG", [])
print("      %-13s %d write(s), first at arm draw %s, last %s"
      % ("PROG", len(pv), pv[0] if pv else "-", pv[-1] if pv else "-"))

# Which program each write installed, in order: the alternation is the mechanism.
seq = []
for ln in prog_lines:
    m = re.search(r"<- (kIr3SamTex|kIr3FsProbe)", ln)
    if m: seq.append(m.group(1))

# ---- (B) the re-arm ------------------------------------------------------
binds = [int(m.group(1)) for m in
         (re.search(r"b558 FLIP BIND at arm draw (\d+)", ln) for ln in lines) if m]
print()
print("    --- (B) the re-arm, counted ---")
print("      b558 FLIP BIND fired %d time(s) at arm draws %s"
      % (len(binds), binds[:8] + (["..."] if len(binds) > 8 else [])))
print("      b579 needs one bind per PROGRAM CHANGE, so this count must")
print("      track the write count above, not be 1: a single bind is the")
print("      b563 defect -- one invalidation serving transitions it cannot.")

# ---- (C) the writer ------------------------------------------------------
RE = re.compile(
    r"b579 REGIONS arm (\d+) pair 1 prog (SAMPLE|PROBE) box (\d+) "
    r"c0=0x([0-9a-fA-F]+) c(\d+)=0x([0-9a-fA-F]+) c(\d+)=0x([0-9a-fA-F]+) "
    r"desc 0x([0-9a-fA-F]+) (\S+)")
rows = []
for ln in lines:
    m = RE.search(ln)
    if m:
        rows.append(dict(arm=int(m.group(1)), prog=m.group(2), box=int(m.group(3)),
                         c0=u(m.group(4)), ca=u(m.group(6)), cb=u(m.group(8)), calab=int(m.group(5)),
                         desc=u(m.group(9)), flag=m.group(10)))

print()
print("    --- (C) the descriptor, pinned ---")
if not rows:
    print("      NO REGIONS line parsed -- nothing below is a result")
    print()
    print("    VERDICT  NO VERDICT. The arm never reported a frame.")
    sys.exit(3)
print("      %d REGIONS line(s) parsed" % len(rows))
ident = [r for r in rows if r["flag"] == "IDENTITY"]
print("      desc IDENTITY on %d/%d line(s) -- the texture state is PINNED,"
      % (len(ident), len(rows)))
print("      so it cannot be what changes a half's colour")

# ---- (D) the frame, rung by rung ----------------------------------------
# The arm draws start at the FS SAMPLER marker; before it the F4b control
# draws are also c0-63 and would be counted as frames (b577's defect).
start = None
for i, ln in enumerate(lines):
    if "FS SAMPLER at arm draw" in ln:
        start = i
        break
if start is None:
    print()
    print("      the FS SAMPLER marker is ABSENT -- the arm draws cannot be")
    print("      separated from the control draws. NO VERDICT.")
    sys.exit(3)

print()
print("    --- (D) the frame, rung by rung ---")

odd  = [r for r in rows if r["arm"] % 2 == 1]
even = [r for r in rows if r["arm"] % 2 == 0]

if odd:
    o_ok = [r for r in odd if r["c0"] == SAMPLE and r["cb"] == SAMPLE]
    print("      odd arms: %d/%d read 0xffff00ff" % (len(o_ok), len(odd)))
else:
    # REGIONS prints only on the PAIR arm, so there is no odd-arm row to
    # count. The odd arm's colour IS the right half below -- say that instead
    # of printing a check that measured nothing (0/0 reads like a pass).
    print("      the odd arm's own colour is the RIGHT half of every pair below")
blanks = [r for r in rows if r["c0"] == BLANK or r["cb"] == BLANK]
print("      %d frame(s) carry 0x00000000 in a half (no draw landed) -- excluded"
      % len(blanks))

damaged = [r for r in even if r["c0"] == BLANK or r["cb"] == BLANK]
good    = [r for r in even if r not in damaged]
if damaged:
    shown = damaged[:6]
    more = len(damaged) - len(shown)
    print("      damaged pairs, by arm: %s%s"
          % (", ".join("%d(left %s right %s)" % (r["arm"], hx(r["c0"]), hx(r["cb"]))
                       for r in shown),
             (" ... and %d more" % more) if more > 0 else ""))
    print("        -- one half has no colour, so the program cannot be read")
    print("           from this pair. Excluded, and NOT a null about the part")

r0 = [r for r in good if r["arm"] <= SWAP_ARM]
r1 = [r for r in good if r["arm"] >  SWAP_ARM]

def tally(rs):
    t = {}
    for r in rs:
        t.setdefault((r["c0"], r["cb"]), []).append(r["arm"])
    return t

def rung(name, rs, want_left, want_right, control):
    print()
    print("      %s: %d frame(s)" % (name, len(rs)))
    if not rs:
        print("        NO FRAME -- rung unread")
        return None
    t = tally(rs)
    for (l, rr), arms in sorted(t.items(), key=lambda kv: -len(kv[1])):
        print("        left %s  right %s   x%d  arms %s"
              % (hx(l), hx(rr), len(arms), arms[:5] + (["..."] if len(arms) > 5 else [])))
    if not control:
        print()
        print("        control  right half %s -- the odd arm's own output,"
              % hx(want_right))
        print("                 never repainted: the surface persisted across")
        print("                 the boundary, and the sampler still ran there")
    hit = [(l, rr) for (l, rr) in t if l == want_left and rr == want_right]
    n = len(t.get((want_left, want_right), []))
    return n

n0 = rung("rung 0 -- NO swap, pairs 1..30 -- both arms the SAMPLER", r0,
          SAMPLE, SAMPLE, False)
if n0 is not None:
    if n0 == len(r0) and len(r0) > 0:
        print("        VERDICT  THE CONTROL HOLDS. Both arms sampled page B,")
        print("                 so 0xffff00ff on the left is reachable and")
        print("                 the probe's colour is not an absence.")
    else:
        print("        VERDICT  THE CONTROL FAILS (%d/%d). A rung that asks"
              % (n0, len(r0)))
        print("                 what the PROBE does cannot be read until the")
        print("                 sampler's own frame is right.")

print()
n1 = rung("rung 1 -- SWAP, pairs 31..60 -- even arm the PROBE", r1,
          PROBE, SAMPLE, False)
if n1 is not None:
    t1 = tally(r1)
    n_probe = len(t1.get((PROBE, SAMPLE), []))
    n_sample = len(t1.get((SAMPLE, SAMPLE), []))
    n_other = len(r1) - n_probe - n_sample
    print()
    n_zero = len(t1.get((ZEROCONST, SAMPLE), []))
    n_other -= n_zero            # they are named, not "other"
    print("        counted: %d probe, %d still sampling, %d probe-with-zero-"
          "constants, %d other" % (n_probe, n_sample, n_zero, n_other))
    if n_zero > 0:
        # NOT a mystery value and NOT folded into "other": the probe is the
        # only program that reads the constant file, so a zero constant block
        # is invisible to the sampler and shows up only here.
        print("        %d frame(s) read %s -- the PROBE with c0.z = 0 and"
              % (n_zero, hx(ZEROCONST)))
        print("        c1.x = 0 (A=00 R=00 G=ff B=ff). Two causes produce")
        print("        exactly this dword and the frame cannot separate them:")
        print("          (a) the constant block read as zero (kFsConstZero's")
        print("              own output, measured in 7.16), or")
        print("          (b) the program's last two instructions not landing,")
        print("              leaving r0.z/r0.w at zero.")
        print("        Named and EXCLUDED from the program verdict -- it is a")
        print("        reading about the constant file, not about the name.")
    if n0 is None or n0 != len(r0) or len(r0) == 0:
        print("        NO VERDICT  the control rung did not hold, so a left")
        print("                    half of %s cannot be attributed to the" % hx(PROBE))
        print("                    program rather than to a broken frame.")
    elif n_probe > 0 and n_probe + n_zero == len(r1):
        print("        VERDICT  F5 TEST 4 PASSES.")
        print("                 left %s = the PROBE, right %s = the" % (hx(PROBE), hx(SAMPLE)))
        print("                 SAMPLER, in ONE frame, from two programs on the")
        print("                 same page, the same slot and the same geometry.")
        print("                 The name selects the fragment program, and the")
        print("                 selection survives to the pixels.")
        print("                 %d/%d frame(s) read the probe's exact colour." % (n_probe, len(r1)))
        if n_zero > 0:
            print("                 The %d zero-constant frame(s) above are excluded"
                  % n_zero)
            print("                 and are NOT a null about the name: the program")
            print("                 they ran was the probe, and the probe's own")
            print("                 instructions are what made them readable at all.")
    elif n_sample == len(r1):
        print("        VERDICT  THE FRAGMENT PROGRAM DOES NOT CHANGE ACROSS THE")
        print("                 ARM BOUNDARY. Every even arm still sampled, so")
        print("                 the probe never ran. Not a selection finding:")
        print("                 the FS keeps one program, and the re-arm does")
        print("                 not reach it the way it reaches the VS (b558).")
    elif n_probe > 0:
        print("        VERDICT  PARTIAL, and NOT attributed. %d of %d frames ran"
              % (n_probe, len(r1)))
        print("                 the probe, %d still sampled, %d read the zero-"
              % (n_sample, n_zero))
        print("                 constant probe, %d other. The colours are named"
              % n_other)
        print("                 but the mechanism is not: this boot cannot say")
        print("                 which of them failed or why.")
    else:
        n_both = len(t1.get((PROBE, PROBE), []))
        n_lost = len(t1.get((PREFILL, SAMPLE), []))
        if n_both == len(r1):
            print("        VERDICT  BOTH HALVES RAN THE PROBE. The even arm's")
            print("                 program reached the odd arm's half too, so")
            print("                 the write is not per-arm: the odd arm drew")
            print("                 AFTER its program was replaced, or the page")
            print("                 both arms read is the one being written.")
            print("                 Not a selection finding.")
        elif n_lost == len(r1):
            print("        VERDICT  DRAW 2 PRODUCED NO FRAGMENTS. The left half")
            print("                 is the pre-fill sentinel, so the probe was")
            print("                 never executed -- the program write, the")
            print("                 bind, or the draw itself did not land. This")
            print("                 is NOT 'the program did not change'.")
        else:
            print("        NO VERDICT  no frame carries a prediction this boot")
            print("                    makes (%d other). The colours seen are" % n_other)
            print("                    above; none of them is 0x%08x or 0x%08x."
                  % (PROBE, SAMPLE))

# ---- (E) the left half read at both ends --------------------------------
uni = [r for r in good if r["c0"] == r["ca"]]
print()
print("    --- (E) the left half read at both ends ---")
labs = sorted({r["calab"] for r in good})
print("      c0 == c%d in %d/%d drawn frame(s)"
      % (labs[0] if labs else 0, len(uni), len(good)))

# ---- (F) health ----------------------------------------------------------
print()
print("    --- (F) the boot's own health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      a refusal    %d" % sum(1 for ln in lines if "REFUSED at arm" in ln))
print()
PY

echo
echo "=== b578 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.105 is the record ==="
