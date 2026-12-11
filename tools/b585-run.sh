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
TAG="${1:-b585}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b585-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b585-preflight.strings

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
    for t in "b585 F arm %u flush %u off %u c0z 0x%08x" \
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

echo "=== b585: the flush removed on arms 30..59 -- is it what delivers the state? ==="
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

echo "=== boot: flash b585, live capture ${LIVE_SECS}s ==="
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

NFA, NFB = 30, 59          # the arms whose flush is skipped (must match the kernel)

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

# b585 F arm %u flush %u off %u c0z 0x%08x -- CPU wrote this, the draw must read it
F = []
for ln in lines:
    m = re.search(r"b585 F arm (\d+) flush (\d) off (\d+) c0z (0x[0-9a-fA-F]+)", ln)
    if m:
        F.append(dict(arm=int(m.group(1)), flush=int(m.group(2)),
                      off=int(m.group(3)), wrote=u(m.group(4))))

print()
print("    --- (A) the flush, as issued ---")
if not F:
    print("      NO b585 F LINE PARSED. This capture does not carry this boot's")
    print("      per-arm flush decision, so it cannot say whether a skipped")
    print("      flush changed anything. Refusing -- b584's capture has the tag")
    print("      and the colours but not the flush, and reading it as a null")
    print("      here would be the exact error this line exists to prevent.")
    sys.exit(1)
print("      %d per-arm line(s)" % len(F))
fl = [f for f in F if f["flush"] == 1]
nf = [f for f in F if f["flush"] == 0]
print("      flush 1: %d arm(s)   flush 0: %d arm(s)" % (len(fl), len(nf)))
if nf:
    print("      the skipped range is %d..%d, so the arms are %s%s"
          % (NFA, NFB, [f["arm"] for f in nf][:6],
             " ..." if len(nf) > 6 else ""))
if not nf:
    print("      ** NO arm had its flush skipped -- the gate did not fire, so")
    print("         this boot cannot answer the question it was built for.")
    sys.exit(1)

# The colour, from REGIONS, which labels its own arm: `arm N` has c0 = the left
# half = arm N and c32 = the right half = arm N-1.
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
    print("      Refusing.")
    sys.exit(1)
if amb:
    print("      ** %d arm(s) report two different colours and are EXCLUDED: %s"
          % (len(set(amb)), sorted(set(amb))[:12]))

# What the GPU must read, computed from the dword the CPU says it wrote: the
# probe is r0 = (1.0, 1.0, c0.z, c1.x), so R = unorm8(c0.z) and G = B = 0xff.
# A is the block's c1.x -- 1.0 at page+0, 0 at page+128 -- which is why the two
# families differ in the top byte and nowhere else.
def expect_from_wrote(wrote, off):
    x = struct.unpack("<f", struct.pack("<I", wrote))[0]
    r = int(x * 255.0 + 0.5) & 0xff
    a = 0xff if off == 0 else 0x00
    return (a << 24) | (r << 16) | 0xffff

rows = []
for f in F:
    if f["arm"] in col and f["arm"] not in amb:
        rows.append(dict(f, got=col[f["arm"]],
                         exp=expect_from_wrote(f["wrote"], f["off"])))
# Arm 1 draws before the probe is pinned (PROG fires at arm draw 2), so it is
# the sampler. NAMED and exempt -- never folded into the control.
rows = [r for r in rows if r["arm"] != 1]
if len(rows) < 60:
    print("      only %d arm(s) can be judged -- too few to call a population."
          % len(rows))
    print("      Refusing.")
    sys.exit(1)

ok = [r for r in rows if r["got"] == r["exp"]]
bad = [r for r in rows if r["got"] != r["exp"]]
fl_ok = [r for r in rows if r["flush"] == 1 and r["got"] == r["exp"]]
fl_bad = [r for r in rows if r["flush"] == 1 and r["got"] != r["exp"]]
nf_ok = [r for r in rows if r["flush"] == 0 and r["got"] == r["exp"]]
nf_bad = [r for r in rows if r["flush"] == 0 and r["got"] != r["exp"]]

print()
print("    --- (B) did the draw read what the CPU wrote? ---")
print("      flushed   : %d/%d name themselves" % (len(fl_ok), len(fl_ok) + len(fl_bad)))
print("      UNflushed : %d/%d name themselves" % (len(nf_ok), len(nf_ok) + len(nf_bad)))

if nf_bad:
    print()
    print("      %-6s %-8s %-12s %-12s %s"
          % ("arm", "flush", "got", "expected", "c0z the CPU wrote"))
    for r in nf_bad[:16]:
        print("      %-6d %-8d %-12s %-12s %s"
              % (r["arm"], r["flush"], hx(r["got"]), hx(r["exp"]), hx(r["wrote"])))

# How stale is a wrong read? A value that names an EARLIER arm says the line was
# last fetched then, which is a mechanism; a value that is neither says the read
# is not simply one fetch behind and must not be reported as one.
dist = []
for r in nf_bad:
    rr = (r["got"] >> 16) & 0xff
    dist.append(r["arm"] - rr)
if dist:
    print()
    print("      the wrong reads name arms %s behind"
          % sorted(set(dist))[:8] if len(set(dist)) <= 8 else
          "      the wrong reads are spread over %d distances" % len(set(dist)))

print()
if fl_bad:
    print("    VERDICT  THE CONTROL FAILED, so this boot cannot answer anything.")
    print("             %d of %d FLUSHED arms did not name themselves, and the"
          % (len(fl_bad), len(fl_ok) + len(fl_bad)))
    print("             flushed arms are the ones whose behaviour is already")
    print("             measured. Refusing to read the unflushed family against a")
    print("             control that did not hold.")
elif nf_bad and not nf_ok:
    print("    VERDICT  THE FLUSH IS THE DELIVERY, and the latch is explained.")
    print("             All %d flushed arms name themselves and NONE of the %d"
          % (len(fl_ok), len(nf_ok) + len(nf_bad)))
    print("             unflushed arms do. The constant page reaches the GPU only")
    print("             because drawPrepare() pushes it, and drawPrepare() runs")
    print("             ONCE PER ARM -- so a second draw inside an arm has no")
    print("             flush between it and the rewrite, which is exactly the")
    print("             per-arm latch (§7.106) with a mechanism instead of a")
    print("             description. The fix is per-draw delivery: flush (or write")
    print("             through) between the rewrite and the draw.")
elif nf_ok and not nf_bad:
    print("    VERDICT  THE FLUSH IS NOT THE DELIVERY. This part snoops its own")
    print("             memory: all %d unflushed arms still read the dword the"
          % len(nf_ok))
    print("             CPU wrote in the same arm, so the page needs no push.")
    print("             The latch is therefore NOT a coherency problem, and the")
    print("             next boot looks at the SP/RB capture of the descriptor")
    print("             instead -- where b436's per-address fetch cache lives.")
else:
    print("    VERDICT  MIXED: %d of %d unflushed arms name themselves and %d do"
          % (len(nf_ok), len(nf_ok) + len(nf_bad), len(nf_bad)))
    print("             not. A mixed answer is the absence of one finding and is")
    print("             reported as such -- it means the read is neither pushed")
    print("             nor snooped but depends on something else that varies.")
    print("             The next instrument must separate those arms.")

print()
print("    --- (C) the boot's own health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      a refusal    %d" % sum(1 for ln in lines if "REFUSED at arm" in ln))
print()
PY

echo
echo "=== b585 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.118 is the record ==="
