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
TAG="${1:-b586}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b586-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b586-preflight.strings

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
    for t in "b586 F arm %u flush %u off %u c0z 0x%08x" \
             "b584 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 1" \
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
    for t in "b585 F arm %u flush %u off %u c0z 0x%08x" \
             "b583 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 2" \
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

echo "=== b586: the flush restored on every arm -- are b585's two stale reads gone? ==="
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

echo "=== boot: flash b586, live capture ${LIVE_SECS}s ==="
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
import re, struct, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

# b585's two stale arms. Named here BEFORE the boot so the comparison is not a
# hunt through the colours after the fact.
STALE585 = (37, 39)

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

F = []
for ln in lines:
    m = re.search(r"b586 F arm (\d+) flush (\d) off (\d+) c0z (0x[0-9a-fA-F]+)", ln)
    if m:
        F.append(dict(arm=int(m.group(1)), flush=int(m.group(2)),
                      off=int(m.group(3)), wrote=u(m.group(4))))

print()
print("    --- (A) the flush, as issued ---")
if not F:
    print("      NO b586 F LINE PARSED. This capture is not this boot's -- b585")
    print("      prints `b585 F`, and this gate will not match it. Refusing,")
    print("      because a b585 capture would answer a different question.")
    sys.exit(1)

# drawPrepare() runs twice per arm (b585: 238 lines / 120 arms), so dedupe by arm
# or every count below is doubled.
byarm = {}
for f in F:
    byarm[f["arm"]] = f
F = [f for a, f in sorted(byarm.items())]
print("      %d line(s) -> %d distinct arm(s)" % (len(lines), len(F)))

# THE REVERT GATE. If any arm still reports flush 0, the change did not take
# and this is not b586's image -- refuse rather than judge a defect as a control.
nf = [f for f in F if f["flush"] == 0]
print("      flush 0 arms: %s" % ([f["arm"] for f in nf] if nf else "none"))
if nf:
    print("      ** the skip is STILL PRESENT on %d arm(s). The revert did not"
          % len(nf))
    print("         reach this image, so this boot cannot be read as the")
    print("         reversal test. Refusing.")
    sys.exit(1)

col = {}
amb = []
for ln in lines:
    m = re.search(r"REGIONS arm (\d+) pair 1 prog \w+ box \d+ "
                  r"c0=(0x[0-9a-fA-F]+) c31=0x[0-9a-fA-F]+ "
                  r"c32=(0x[0-9a-fA-F]+) desc 0x[0-9a-fA-F]+ ([\w-]+)", ln)
    if m:
        a = int(m.group(1))
        for arm, c in ((a, u(m.group(2))), (a - 1, u(m.group(3)))):
            if arm in col and col[arm] != c:
                amb.append(arm)
            col[arm] = c
if not col:
    print("      NO REGIONS LINE PARSED -- no colour can be attributed to an arm.")
    sys.exit(1)
if amb:
    print("      ** %d arm(s) report two colours and are EXCLUDED: %s"
          % (len(set(amb)), sorted(set(amb))[:12]))

# Same conversion b584/b585 used: the probe is r0 = (1.0, 1.0, c0.z, c1.x), so
# R = unorm8(c0.z) and A is the block's c1.x -- 1.0 at +0, 0 at +128.
def expect_from_wrote(wrote, off):
    x = struct.unpack("<f", struct.pack("<I", wrote))[0]
    r = int(x * 255.0 + 0.5) & 0xff
    a = 0xff if off == 0 else 0x00
    return (a << 24) | (r << 16) | 0xffff

rows = []
for f in F:
    if f["arm"] in col and f["arm"] not in amb and f["arm"] != 1:
        rows.append(dict(f, got=col[f["arm"]],
                         exp=expect_from_wrote(f["wrote"], f["off"])))
if len(rows) < 100:
    print("      only %d arm(s) can be judged -- too few to call a population."
          % len(rows))
    print("      Refusing.")
    sys.exit(1)

ok = [r for r in rows if r["got"] == r["exp"]]
bad = [r for r in rows if r["got"] != r["exp"]]

print()
print("    --- (B) with the flush restored, does every arm name itself? ---")
print("      %d/%d judged arms name themselves" % (len(ok), len(rows)))

# The two arms b585 caught, printed whether or not they pass: the whole point of
# this boot is those two rows, and a verdict that only prints failures would let
# "they were never sampled" look like "they were fixed".
print()
print("      b585's two stale arms, this boot:")
print("      %-6s %-6s %-12s %-12s %s"
      % ("arm", "off", "got", "expected", ""))
for r in rows:
    if r["arm"] in STALE585:
        print("      %-6d %-6d %-12s %-12s%s"
              % (r["arm"], r["off"], hx(r["got"]), hx(r["exp"]),
                 "" if r["got"] == r["exp"] else "   <-- STILL STALE"))
missing = [a for a in STALE585 if a not in {r["arm"] for r in rows}]
if missing:
    print("      ** arm(s) %s were not judged at all -- absent or ambiguous."
          % missing)

if bad:
    print()
    print("      %-6s %-6s %-12s %-12s" % ("arm", "off", "got", "expected"))
    for r in bad[:16]:
        print("      %-6d %-6d %-12s %-12s"
              % (r["arm"], r["off"], hx(r["got"]), hx(r["exp"])))

print()
stale_again = [r for r in bad if r["arm"] in STALE585]
if not bad:
    print("    VERDICT  THE FLUSH IS BACK AND b585 IS CONFIRMED IN BOTH")
    print("             DIRECTIONS. All %d judged arms name themselves, and the"
          % len(rows))
    print("             two arms that read stale without the flush -- 37 and 39 --")
    print("             read correctly with it. So the staleness WAS the missing")
    print("             flush, the defect is out of the driver, and §7.118's")
    print("             reading stands: the page is only mostly coherent and the")
    print("             flush is a real safety net, not the answer to §7.106.")
elif stale_again:
    print("    VERDICT  THE STALENESS WAS NOT THE FLUSH.")
    print("             With the flush restored on every arm, arm(s) %s STILL do"
          % [r["arm"] for r in stale_again])
    print("             not name themselves. b585's attribution is therefore")
    print("             wrong: removing the flush was not what made those two")
    print("             read stale, and the cause is somewhere that this boot did")
    print("             not vary. §7.118 must be marked CORRECTED.")
else:
    print("    VERDICT  MIXED: %d of %d judged arms disagree, and none of them is"
          % (len(bad), len(rows)))
    print("             one of b585's two. So the flush restored 37 and 39 and")
    print("             something else is wrong on %s -- a different fault from"
          % [r["arm"] for r in bad[:6]])
    print("             the one this boot was built to reverse. Reported as")
    print("             such, not folded into a pass.")

print()
print("    --- (C) the boot's own health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      sessions     %d" % sum(1 for ln in lines if "##### SESSION" in ln))
print()
PY

echo
echo "=== b586 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.119 is the record ==="
