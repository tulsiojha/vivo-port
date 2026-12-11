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
TAG="${1:-b583}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b583-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b583-preflight.strings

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
    # b581's own code and against `strings -a out/b581-b1.img`. The b565 defect
    # was a required string inherited from the previous boot that the new one
    # had replaced; the b566 defect was a check for a symbol -O2 does not emit.
    #
    # b581 adds ONE line and removes nothing, so the list keeps every b580
    # string and adds "b581 T". That is what makes this check a test that the
    # flash is the image just built: b580-b1.img does not carry it.
    local t
    for t in "b583 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 2" \
             "b582 C arm %u c0z 0x%08x expect 0xff%02xffff" \
             "b581 T arm %u pair %u seq %u gap %u us dur %u us fv 0x%08x subs %u" \
             "b580 ARM arm %u pair %u seq %u" \
             "b579 REGIONS arm %u pair 1" \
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
    echo "    preflight: b583's L line is IN (the declared base, twice issued),"
    echo "               plus b582's arm number and b580's ring position"
    echo "               b578 REGIONS, PAIR BLEND ON and mipb0 are ABSENT"
    echo "               cpus=2 + metal=2, op2_gpu=2047 with SYSMEM clear"
    return 0
}

echo "=== b583: the load issued twice -- is it lost, or is the state cleared? ==="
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

echo "=== boot: flash b583, live capture ${LIVE_SECS}s ==="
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

PREFILL = 0xa5a5a5a5
# 0x0000ffff is the probe with c0.z = 0 AND c1.x = 0: G and B are 0xff because
# the probe's first two moves are IMMEDIATES, so the program ran -- and both
# constants it reads came back zero. No arm has R = 0 (they start at 1), so
# this dword cannot be a stale arm name; it is its own state.
ZEROCONST = 0x0000ffff

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

def red(v):
    return (v >> 16) & 0xff

# ---- (A) transitions -----------------------------------------------------
fired = {}
for ln in lines:
    for pat, key in ((r"b578 FS SAMPLER at arm draw (\d+)", "FS SAMPLER"),
                     (r"b578 OVERLAP ON at arm draw (\d+)", "OVERLAP ON")):
        m = re.search(pat, ln)
        if m:
            fired.setdefault(key, []).append(int(m.group(1)))
prog = [int(m.group(1)) for m in
        (re.search(r"b579 PROG at arm draw (\d+)", ln) for ln in lines) if m]
binds = [int(m.group(1)) for m in
         (re.search(r"b558 FLIP BIND at arm draw (\d+)", ln) for ln in lines) if m]
crec = [(int(m.group(1)), u(m.group(2))) for m in
        (re.search(r"b582 C arm (\d+) c0z (0x[0-9a-fA-F]+)", ln) for ln in lines) if m]
loads = [(int(m.group(1)), u(m.group(2)), u(m.group(3)), int(m.group(4)))
         for m in (re.search(r"b583 L arm (\d+) base (0x[0-9a-fA-F]+) "
                             r"phys (0x[0-9a-fA-F]+) off (\d+)", ln)
                   for ln in lines) if m]

print()
print("    --- (A) the transitions, as fired ---")
for k in ("FS SAMPLER", "OVERLAP ON"):
    v = fired.get(k, [])
    print("      %-13s %s" % (k, ("fired at arm draw %s" % v) if v else "** NEVER FIRED **"))
print("      %-13s %d write(s), first %s last %s"
      % ("PROG", len(prog), prog[0] if prog else "-", prog[-1] if prog else "-"))
print("      %-13s %d bind(s)" % ("FLIP BIND", len(binds)))

# ---- (B) the writer ------------------------------------------------------
rows = []
for ln in lines:
    m = re.search(r"b579 REGIONS arm (\d+) pair 1 prog (\w+) box (\d+) "
                  r"c0=(0x[0-9a-fA-F]+) c(\d+)=(0x[0-9a-fA-F]+) "
                  r"c(\d+)=(0x[0-9a-fA-F]+) desc (0x[0-9a-fA-F]+) ([\w-]+)", ln)
    if m:
        # groups: 1 arm, 2 prog, 3 box, 4 c0, 5 c31 label, 6 c31,
        #         7 c32 label, 8 c32, 9 desc, 10 IDENTITY/DESC-MOVED.
        # group(7) is the LABEL 32, not the colour -- reading it as the
        # colour makes every right half look stale, which is what the first
        # fixture run showed.
        rows.append(dict(arm=int(m.group(1)), prog=m.group(2),
                         left=u(m.group(4)), right=u(m.group(8)),
                         desc=u(m.group(9)), flag=m.group(10)))
arms = [int(m.group(1)) for m in
        (re.search(r"b580 ARM arm (\d+)", ln) for ln in lines) if m]

print()
print("    --- (B) the writer ---")
print("      %d REGIONS, %d ARM line(s), %d C line(s)"
      % (len(rows), len(arms), len(crec)))
ident = [r for r in rows if r["flag"] == "IDENTITY"]
print("      desc IDENTITY on %d/%d line(s)" % (len(ident), len(rows)))
print("      PROG %d, FLIP BIND %d -- the program is written ONCE and never"
      % (len(prog), len(binds)))
print("      again, so it cannot be this boot's variable")

print()
print("    --- (B2) the load, and the address it declares ---")
if not loads:
    print("      NO b583 L LINE PARSED. This capture cannot say what address the")
    print("      draw named for the constant file, so the address family is NOT")
    print("      excluded -- it is unmeasured. Refusing to read that as a null.")
else:
    print("      %d load line(s)" % len(loads))
    badbase = [l for l in loads if l[1] != (l[2] + l[3]) & 0xffffffff]
    zerophys = [l for l in loads if l[2] == 0]
    offs = sorted({l[3] for l in loads})
    print("      base == phys + off on %d/%d" % (len(loads) - len(badbase), len(loads)))
    print("      phys != 0 on %d/%d" % (len(loads) - len(zerophys), len(loads)))
    print("      off value(s): %s" % (offs,))
    if badbase:
        print("      ** %d arm(s) declare a base that is not phys+off: %s"
              % (len(badbase), [l[0] for l in badbase]))
    if zerophys:
        print("      ** %d arm(s) have phys 0 -- the GPU would read address 0: %s"
              % (len(zerophys), [l[0] for l in zerophys]))
    if not badbase and not zerophys:
        print("      VERDICT  THE ADDRESS IS CORRECT ON EVERY ARM. The zeros are")
        print("               NOT an address problem: the draw named the page the")
        print("               CPU wrote. That family is excluded by measurement.")
    ws = [int(m.group(1)) for m in
          (re.search(r"b580 ARM arm \d+ pair \d+ seq \d+ start \d+ w (\d+)", ln)
           for ln in lines) if m]
    if ws:
        print("      stream width: %d..%d dwords (b582 measured 155..172; the"
              % (min(ws), max(ws)))
        print("      duplicate load adds 3 per submission, so 158..175 is the")
        print("      signature that it reached the stream at all)")

# ---- (C) the frame names its arm ----------------------------------------
print()
print("    --- (C) does the frame name the arm that drew it? ---")
if not rows:
    print("      NO REGIONS LINE PARSED -- no verdict is possible.")
    sys.exit(1)
if not loads:
    # b583's own gate, and it has to come before the arm judgement: a b582
    # capture HAS REGIONS lines and arm-named colours, so without this the
    # verdict would happily judge a boot whose load was never duplicated and
    # report the eight arms as a result of a change that boot did not make.
    print("      NO b583 L LINE PARSED. The load was not named in this capture,")
    print("      so the duplicate did not run and this is not this boot's log.")
    print("      Refusing to judge it as one.")
    sys.exit(1)
if not crec:
    # The gate that stops this verdict reading another boot's capture. A
    # b580/b581 capture HAS REGIONS lines, so `rows` alone would let the
    # colours be judged against arm numbers they were never encoded with --
    # and every one of them would read as "names some other arm". The C line
    # is the only thing this boot prints that the others cannot.
    print("      NO b582 C LINE PARSED. This capture did not encode the arm")
    print("      number in c0.z, so its colours are NOT arm names and cannot")
    print("      be judged as such. Refusing -- this is not this boot's log.")
    sys.exit(1)

# 0xAARRGGBB, R carries the arm number.
def exp(arm):
    return 0xff000000 | ((arm & 0xff) << 16) | 0xffff

# The conversion mode has never been established (truncate vs round), so the
# offset is MEASURED from the halves that are otherwise unremarkable and then
# applied to all of them. An offset shared by every arm is the hardware's; an
# offset shared by eight is the fault's.
deltas = {}
for r in rows:
    for obs, e in ((r["left"], exp(r["arm"])), (r["right"], exp(r["arm"] - 1))):
        if obs != PREFILL:
            deltas[red(obs) - red(e)] = deltas.get(red(obs) - red(e), 0) + 1
off = max(deltas, key=deltas.get) if deltas else 0
print("      conversion offset measured across %d half(s): %+d"
      % (sum(deltas.values()), off))
if off != 0:
    print("      -- a SHARED offset is the unorm8 mode, not staleness; every")
    print("         expectation below is read with it applied.")

def judge(obs, e):
    if obs == PREFILL:
        return "missing", None
    if obs == ZEROCONST:
        return "zero-const", None
    if red(obs) == (red(e) + off) & 0xff:
        return "own", None
    return "names %d" % red(obs), (red(e) - red(obs)) & 0xff

bad = []
exempt = []
for r in rows:
    lk, ld = judge(r["left"], exp(r["arm"]))
    rk, rd = judge(r["right"], exp(r["arm"] - 1))
    # Arm 1 is the boot's OWN first arm and it runs before the probe is
    # written (the PROG line fires at arm draw 2), so it still samples the
    # texture. Arm 2's right half is therefore arm 1's magenta, not a probe
    # colour, and judging it would read a sampler result as a constant.
    # NAMED and exempted -- §7.106's arm-2 rule, same reason.
    if r["arm"] == 2 and rk != "own":
        rk, rd = "arm-1 (sampler, exempt)", None
        exempt.append(r["arm"])
    r["lk"], r["rk"], r["ld"], r["rd"] = lk, rk, ld, rd
    # The exemption marker is not a fault: an exempted half must not be
    # counted as one, or "9 of 60" would name an arm that is correct by
    # construction and hide the eight that are not.
    if lk != "own" or (rk != "own" and not rk.startswith("arm-1")):
        bad.append(r)

n_own = sum(1 for r in rows if r["lk"] == "own") + \
        sum(1 for r in rows if r["rk"] == "own")
print("      %d/%d halves name the arm that drew them"
      % (n_own, 2 * len(rows)))
if exempt:
    print("      arm 2's right half is EXEMPT: arm 1 runs before the probe is")
    print("      written (PROG fires at arm draw 2) and still samples, so that")
    print("      half is the sampler's 0xffff00ff and not a constant reading.")

if bad:
    print()
    print("      %-5s %-16s %-16s %s"
          % ("arm", "left", "right", "expected L/R"))
    for r in bad:
        print("      %-5d %-16s %-16s %s / %s"
              % (r["arm"], r["lk"], r["rk"],
                 hx(exp(r["arm"])), hx(exp(r["arm"] - 1))))

# The period, printed whether or not anything is wrong: a moved period is
# the whole point of the duplicated load, and it is invisible in a pass/fail.
sus = []
for r in bad:
    sus.append(r["arm"] - 1 if r["rk"].startswith(("zero", "missing")) else r["arm"])
if sus:
    print()
    print("      suspect arms (the one whose DRAW is missing, not the one that")
    print("      reports): %s" % sus)
    print("      gaps: %s" % [sus[i+1]-sus[i] for i in range(len(sus)-1)])
    sq = {}
    for ln in lines:
        m = re.search(r"b580 ARM arm (\d+) pair \d+ seq (\d+)", ln)
        if m:
            sq[int(m.group(1))] = int(m.group(2))
    if all(a in sq for a in sus):
        ss = [sq[a] for a in sus]
        print("      seq:  %s" % ss)
        print("      seq gaps: %s" % [ss[i+1]-ss[i] for i in range(len(ss)-1)])

print()
if not bad:
    print("    VERDICT  EVERY HALF NAMES ITS OWN ARM. The constant block is")
    print("             read correctly on all %d arms, so the anomaly is NOT" % len(rows))
    print("             in the constants. The next boot moves to the vertex")
    print("             buffer, the only other input that is not the texture")
    print("             path the per-arm latch already proved unreliable.")
else:
    miss = [r for r in bad if "missing" in (r["lk"], r["rk"])]
    zero = [r for r in bad if "zero-const" in (r["lk"], r["rk"])]
    stale = [r for r in bad if r["ld"] is not None or r["rd"] is not None]
    print("    %d of %d arms did not name themselves." % (len(bad), len(rows)))
    if miss and not stale:
        print("    VERDICT  A LOST DRAW. Every bad half is the pre-fill")
        print("             sentinel, so that arm produced no fragments at all")
        print("             and its constant block was never read. The anomaly")
        print("             is a missing draw, not a stale read.")
    elif zero and not stale and not miss:
        print("    VERDICT  THE CONSTANT BLOCK READ AS ZERO. Every bad half is")
        print("             0x%08x: G and B are 0xff because the probe's first" % ZEROCONST)
        print("             two moves are immediates, so the PROGRAM RAN -- and")
        print("             the two constants it reads (c0.z and c1.x) both came")
        print("             back zero. No arm has R = 0, so this is not a stale")
        print("             arm name. The state load for those submissions did")
        print("             not take effect; the draw then ran against zeros.")
    elif stale and not miss:
        ds = [d for r in stale for d in (r["ld"], r["rd"]) if d is not None]
        ds = sorted(set(ds))
        print("    VERDICT  STALE CONSTANTS, and the distance is measured:")
        print("             %s submission(s) behind." % ds)
        print("             The draw read a constant block that is that many")
        print("             arms old, which names the mechanism instead of")
        print("             inferring it from a colour that was merely wrong.")
    else:
        print("    VERDICT  MIXED: %d half/halves are the sentinel and %d name"
              % (len(miss), len(stale)))
        print("             another arm. A mixed answer is the absence of one")
        print("             finding, and it is reported as such -- not folded")
        print("             into whichever half is larger.")

# ---- (D) health ----------------------------------------------------------
print()
print("    --- (D) the boot's own health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      a refusal    %d" % sum(1 for ln in lines if "REFUSED at arm" in ln))
print()
PY

echo
echo "=== b578 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.105 is the record ==="
