#!/bin/bash
#
# b584: FALSIFICATION -- THE TAG GOES WHERE THE LOAD POINTS.
#
# WHERE b583 LEFT IT (docs/11 §7.116)
#
#   The anomaly is gone. b583 named the block each draw's FS constant load
#   declares and found it two-valued: 112 arms at page+0, 8 arms at page+128,
#   base == phys + off on 120/120. The eight at 128 are 7, 22, 37, 52, 67, 82,
#   97, 112 -- the same eight every boot since b578 -- and they are SLOT 6 OF
#   THE USERSPACE SWEEP:
#
#     OP2Metal.m:1854   in.fsWhere = kWhere[i]
#     OP2Metal.m:1690   kWhere[6] = 6
#     OP2Metal.m:1717   kArm[6]  = "CONST@128    predict BLACK"
#
#   Slot 14 is the guard, refused by name, so a pass is 15 draws and slot 6 of
#   pass p is arm 15p+7. Eight passes -> 120 arms -> the eight, gaps 15, and
#   seq == 2*arm + 2 because a frame is two submissions. The "period of exactly
#   30 submissions" was kWhere's length minus the guard, times two.
#
#   kFsConstZero is (0.78125, 0.78125, 0, 0) in c0 with c1 zero. Under the
#   probe r0 = (1.0, 1.0, c0.z, c1.x) that predicts 0x0000ffff -- which is what
#   b582 measured and read as a lost load, and what the sampler reads as
#   0x00000000, i.e. "predict BLACK", in the arm's own name.
#
# WHAT THIS BOOT CHANGES -- ONE LINE
#
#   b582 wrote the arm tag at page+0 on every arm, so the eight read
#   kFsConstZero's zeros instead of the tag. b584 writes it at the offset the
#   load names, computed locally as (gOP2FsWhere == 6U) ? 128U : 0U because
#   gOP2C3FsConstOff is assigned at :6411, BELOW the write -- reading that
#   global there would hand this arm the PREVIOUS arm's offset.
#
#     tag at +0   (b582)   the eight read 0x0000ffff
#     tag at +off (b584)   the eight should read 0x00<arm>ffff
#
#   A is c1.x and kFsConstZero's c1.x is 0, so the alpha byte on those eight is
#   0x00 and not 0xff. That is predicted here, before the flash.
#
#   The b583 duplicate load is REVERTED (measured inert: width +3 dwords,
#   colour unchanged on 120 arms, period unmoved), so this is b582 plus one
#   line and not two variables.
#
# THE TWO ANSWERS
#
#   all 120 name themselves     -> the tag follows the load; §7.114's stale
#                                  load is excluded; THERE IS NO PERIODIC FAULT
#   the eight stay 0x0000ffff   -> the state those draws read does not come
#                                  from the block the packet declares, and the
#                                  thread re-opens with a sharper question
#
# THE FRAME (unchanged since b582): 60 frames of two arms. The odd arm draws
# the whole 64x64 box, the even one draws x < 32, so the left half carries the
# even arm's colour and the right half the odd one. REGIONS labels its own arm,
# which is why the verdict reads the colour from there and not from the per-arm
# `fs` read-back: b583 lost one of 120 of those lines, and pairing them by
# order would shift every later arm by one and look exactly like a finding.
#
TAG="${1:-b584}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b584-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b584-preflight.strings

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
    for t in "b584 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 1" \
             "b584 C arm %u off %u c0z 0x%08x expect 0x%02x%02xffff" \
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
    for t in "b583 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 2" \
             "b582 C arm %u c0z 0x%08x expect 0xff%02xffff" \
             "b578 REGIONS arm %u pair 1" \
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
    echo "    preflight: b584's tag-at-the-load's-offset line is IN, and the"
    echo "               b583 duplicate-load and b582 tag-at-zero lines are OUT"
    echo "               -- the check runs in both directions, so a stale image"
    echo "               cannot pass it and a correct one cannot fail it"
    echo "               cpus=2 + metal=2, op2_gpu=2047 with SYSMEM clear"
    return 0
}

echo "=== b584: the tag written where the load points -- does slot 6 name itself? ==="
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

echo "=== boot: flash b584, live capture ${LIVE_SECS}s ==="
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

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

# The same integer the kernel uses (op2_b582_arm_const), so the tag is checked
# against a COMPUTATION and not a remembered value. The kernel has no FP, so it
# builds the IEEE754 bits by hand; this is that expression. b582 measured the
# conversion offset to be +0 on 111/120 halves, which is what makes an equality
# test legitimate here instead of an approximation.
def enc(arm):
    if arm == 0:
        return 0
    m = (arm * 512 + 254) // 255
    j = 0
    k = m
    while k > 1:
        k >>= 1
        j += 1
    return (((127 + j - 9) << 23) | ((m - (1 << j)) << (23 - j))) & 0xffffffff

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

# b584 C arm %u off %u c0z 0x%08x expect 0x%02x%02xffff -- the RED byte is the arm
crec = [(int(m.group(1)), int(m.group(2)), u(m.group(3)))
        for m in (re.search(r"b584 C arm (\d+) off (\d+) c0z (0x[0-9a-fA-F]+)", ln)
                  for ln in lines) if m]
# b584 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 1
loads = [(int(m.group(1)), u(m.group(2)), u(m.group(3)), int(m.group(4)))
         for m in (re.search(r"b584 L arm (\d+) base (0x[0-9a-fA-F]+) "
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

# ---- (B) the load, and the block it names --------------------------------
print()
print("    --- (B) the load, and the block it names ---")
if not loads:
    print("      NO b584 L LINE PARSED. This capture cannot say what block the")
    print("      draw named, so the comparison below is unmeasured. Refusing to")
    print("      read that as a null.")
    sys.exit(1)
print("      %d load line(s)" % len(loads))
badbase = [l for l in loads if l[1] != (l[2] + l[3]) & 0xffffffff]
zerophys = [l for l in loads if l[2] == 0]
offs = sorted({l[3] for l in loads})
print("      base == phys + off on %d/%d" % (len(loads) - len(badbase), len(loads)))
print("      phys != 0 on %d/%d" % (len(loads) - len(zerophys), len(loads)))
print("      off value(s): %s" % (offs,))
loff = {l[0]: l[3] for l in loads}
off128 = sorted(a for a, o in loff.items() if o == 128)
print("      arms with off 128: %s" % off128)
ws = [int(m.group(1)) for m in
      (re.search(r"b580 ARM arm \d+ pair \d+ seq \d+ start \d+ w (\d+)", ln)
       for ln in lines) if m]
if ws:
    print("      stream width: %d..%d dwords (b583 measured 158..175 WITH the"
          % (min(ws), max(ws)))
    print("      duplicate load; it is reverted here, so 155..172 is the")
    print("      signature that the duplicate is gone)")

# ---- (C) THE ONE TEST ----------------------------------------------------
print()
print("    --- (C) the tag, written where the load points ---")
if not crec:
    print("      NO b584 C LINE PARSED. This capture did not write the tag at the")
    print("      load's offset, so it is not this boot's log. Refusing -- b583's")
    print("      capture carries `b583 C arm %u c0z`, which this gate does not")
    print("      match, and that mismatch is the point of the gate.")
    sys.exit(1)

# The colour comes from the REGIONS line, which LABELS ITS OWN ARM: `arm N` has
# c0 = the left half = arm N, and c32 = the right half = arm N-1. Pairing the
# per-arm `fs` read-back to an arm by ORDER is not available here -- b583's
# capture lost one of 120 of those lines, and a single loss shifts every later
# arm by one and would have misaligned sixty arms while looking like a finding.
rows = []
for ln in lines:
    m = re.search(r"b579 REGIONS arm (\d+) pair 1 prog (\w+) box (\d+) "
                  r"c0=(0x[0-9a-fA-F]+) c31=(0x[0-9a-fA-F]+) "
                  r"c32=(0x[0-9a-fA-F]+) desc (0x[0-9a-fA-F]+) ([\w-]+)", ln)
    if m:
        a = int(m.group(1))
        rows.append((a, u(m.group(4))))          # left half = arm a
        rows.append((a - 1, u(m.group(6))))      # right half = arm a-1
col = {}
for a, c in rows:
    col.setdefault(a, []).append(c)

# Two readings of the same arm must agree, or the arm is excluded by name
# rather than averaged: a half that disagrees with itself is a damaged pair,
# which is not a colour (b575/b578's rule).
amb = sorted(a for a, v in col.items() if len(set(v)) > 1)
col = {a: v[0] for a, v in col.items() if len(set(v)) == 1}

judged_arms = [a for a in sorted(col) if a in loff and a != 1]
print("      %d C line(s), %d load line(s), %d arm(s) carry a colour"
      % (len(crec), len(loads), len(col)))
if amb:
    print("      ** %d arm(s) report two different colours for the same half and"
          % len(amb))
    print("         are EXCLUDED by name: %s" % amb[:12])
if len(judged_arms) < 110:
    print("      only %d arm(s) can be judged of 120 -- too few to call a"
          % len(judged_arms))
    print("      population. Refusing.")
    sys.exit(1)

# C1 -- the write and the load name the SAME block. These are two independent
# computations in the kernel: the load reads gOP2C3FsConstOff, and the write
# computes (gOP2FsWhere == 6) ? 128 : 0 locally because that global is assigned
# BELOW the write. If they disagree, the tag went somewhere the draw does not
# read and every colour below is moot.
coff = {c[0]: c[1] for c in crec}
both = sorted(set(loff) & set(coff))
mism = [a for a in both if loff[a] != coff[a]]
print("      the write and the load name the same block on %d/%d arm(s)"
      % (len(both) - len(mism), len(both)))
if mism:
    print("      ** they DISAGREE on %s (load %s / write %s)"
          % (mism[:12], [loff[a] for a in mism[:12]], [coff[a] for a in mism[:12]]))

# C2 -- the tag is the number the encoder produces. A remembered value is not a
# check; b566 typed a register word and the kernel was right.
badenc = [c for c in crec if c[2] != enc(c[0])]
print("      the tag equals the encoder's own value on %d/%d arm(s)"
      % (len(crec) - len(badenc), len(crec)))
if badenc:
    print("      ** %s" % [(c[0], hx(c[2]), hx(enc(c[0]))) for c in badenc[:8]])

# C3 -- the colour against the block that arm's load names.
#   off 0   -> the tag sits in the block the draw reads, and kFsConst's c1.x is
#              1.0, so A = 0xff:  0xff<arm>ffff
#   off 128 -> the tag sits in kFsConstZero, whose c1.x is 0, so A = 0x00:
#              0x00<arm>ffff
# The alpha byte is the ONLY difference between the two families and it is
# predicted from the BLOCK'S CONTENTS, before the flash, not after it.
def exp(arm, off):
    a = 0xff if off == 0 else 0x00
    return (a << 24) | ((arm & 0xff) << 16) | 0xffff

f0 = [a for a in judged_arms if loff[a] == 0]
f128 = [a for a in judged_arms if loff[a] == 128]
ok0 = [a for a in f0 if col[a] == exp(a, 0)]
ok128 = [a for a in f128 if col[a] == exp(a, 128)]
bad = [a for a in judged_arms if col[a] != exp(a, loff[a])]

print()
print("      %-6s %-6s %-12s %-12s %s"
      % ("arm", "off", "got", "expected", ""))
for a in f128:
    print("      %-6d %-6d %-12s %-12s%s"
          % (a, loff[a], hx(col[a]), hx(exp(a, 128)),
             "" if col[a] == exp(a, 128) else "   <-- MISMATCH"))
print("      (%d further off-0 arms are not listed; %d/%d of them match)"
      % (len(f0), len(ok0), len(f0)))
print()
print("      off 0   : %d/%d read 0xff<arm>ffff" % (len(ok0), len(f0)))
print("      off 128 : %d/%d read 0x00<arm>ffff" % (len(ok128), len(f128)))
if bad:
    print()
    print("      %-6s %-6s %-12s %-12s" % ("arm", "off", "got", "expected"))
    for a in bad[:16]:
        print("      %-6d %-6d %-12s %-12s"
              % (a, loff[a], hx(col[a]), hx(exp(a, loff[a]))))

print()
if amb:
    # A pass on a reduced population must SAY SO in the verdict, not only
    # above it: 119 of 120 is a different claim from 120 of 120, and the
    # difference is an arm whose own two halves disagree.
    print("    NOTE     %d arm(s) were excluded by name above, so the population"
          % len(amb))
    print("             is %d of 120 and not all of it." % len(judged_arms))
    print()
if not bad:
    print("    VERDICT  THE TAG FOLLOWS THE LOAD.")
    print("             All %d judged arms read the block their own `where`" % len(judged_arms))
    print("             declares and name themselves out of it -- including the")
    print("             eight that read kFsConstZero at +128, which now read")
    print("             0x00<arm>ffff instead of 0x0000ffff. The eight are slot 6")
    print("             of the userspace sweep doing what slot 6 is for.")
    print("             §7.114's 'the load did not take effect' is EXCLUDED by")
    print("             construction: the load delivered a block and the block was")
    print("             read; it simply has 0 in c0.z and c1.x.")
    print("             THERE IS NO PERIODIC FAULT. The thread is closed.")
elif len(ok0) == len(f0) and len(ok128) == 0 and \
        all(col[a] == 0x0000ffff for a in f128):
    print("    VERDICT  THE LOAD READS A BLOCK THIS WRITE DOES NOT REACH.")
    print("             All %d off-0 arms name themselves, and all %d off-128 arms"
          % (len(f0), len(f128)))
    print("             still read 0x0000ffff with the tag written at +128. So the")
    print("             state those draws read does not come from the block the")
    print("             packet declares. §7.114's stale load STANDS, and the")
    print("             question becomes where the state does come from.")
    print("             This is the outcome that re-opens the thread.")
else:
    print("    VERDICT  MIXED: %d of %d judged arms disagree with their block."
          % (len(bad), len(judged_arms)))
    print("             %d/%d off-0 and %d/%d off-128 match. A mixed answer is the"
          % (len(ok0), len(f0), len(ok128), len(f128)))
    print("             absence of one finding and is reported as such, not folded")
    print("             into whichever family is larger.")

# ---- (D) health ----------------------------------------------------------
print()
print("    --- (D) the boot's own health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      a refusal    %d" % sum(1 for ln in lines if "REFUSED at arm" in ln))
print()
PY

echo
echo "=== b584 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.116 is the record ==="
